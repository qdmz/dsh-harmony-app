/**
 * 设备与连接（1.0.9 补齐，对齐安卓 DevicesScreen 四页签）：
 * 本机连接 / 已配对设备 / 中转与局域网 / 收件箱与开关。
 *
 * 接口（路径以安卓 core/Endpoints.kt 为准，统一带 API_PREFIX）：
 *  - GET /status（getStatus）、GET /connection-info（getConnectionInfo）刷新线路
 *  - GET /health（getHealth，公开端点）逐条线路探活
 *  - GET /paired-devices、POST /paired-devices/revoke {deviceId}
 *  - GET /relay/config、POST /relay/config/save {key:value}、POST /relay/enabled {enabled}
 *  - POST /relay/reconnect、GET /relay/diagnostics、POST /relay/probe、
 *    POST /relay/check-port、POST /relay/restart-sidecar
 *  - GET /inbox/status、POST /inbox/auto {enabled}、POST /inbox/clear {confirm:true}
 *  - GET /narration、POST /narration {enabled}
 *  - POST /device-credential/revoke（revokeCredential，解除配对时尽力通知宿主）
 * 本地多宿主走 Store：listHostSessions / loadHostSession / setCurrentHost /
 * removeHostSession / saveHostSession（改名、线路增删与首选）。
 * 与安卓的差异：鸿蒙 HostSession 无 pairedAt，配对电脑行不显示配对时间；
 * 切换宿主后停留在本页刷新（安卓跳会话列表）；每条已配对电脑多一个删除入口
 * （设置页已有同口径删除，任务要求切换/删除齐全）。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient, API_PREFIX } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { ApiError, ConnectCandidate, ConnectionInfo, HostSession } from '../common/Models';
import {
  listHostSessions, loadHostSession, removeHostSession, saveHostSession, setCurrentHost
} from '../common/Store';
import { clearHostCache } from '../common/ChatCache';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { formatSize, formatTime } from '../common/Util';
import { EmptyState, InfoBanner, PageHeader, SectionTitle, StatusChip } from '../components/Ui';
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay } from '../components/NavDrawer';

interface KvRow {
  key: string;
  value: string;
}

interface DeviceRow {
  deviceId: string;
  name: string;
  sub: string;
  self: boolean;
}

interface CandidateRow {
  candidate: ConnectCandidate;
  index: number;
  key: string;
}

function numOf(o: Record<string, Object> | null, key: string): number {
  if (!o) {
    return 0;
  }
  const v: Object | undefined = o[key];
  return typeof v === 'number' ? v as number : 0;
}

function strOf(o: Record<string, Object> | null, key: string): string {
  if (!o) {
    return '';
  }
  const v: Object | undefined = o[key];
  return typeof v === 'string' ? v as string : '';
}

function objOf(o: Record<string, Object> | null, key: string): Record<string, Object> | null {
  if (!o) {
    return null;
  }
  const v: Object | undefined = o[key];
  return v !== undefined && v !== null && typeof v === 'object' && !Array.isArray(v) ?
    v as Record<string, Object> : null;
}

function displayValue(v: Object | undefined): string {
  if (v === undefined || v === null) {
    return '';
  }
  if (typeof v === 'string') {
    return v as string;
  }
  if (typeof v === 'number' || typeof v === 'boolean') {
    return String(v);
  }
  const s: string = JSON.stringify(v);
  return s.length > 300 ? s.substring(0, 300) + '…' : s;
}

/** 顶层键值行（安卓 ReadableData 的等价物：标量直显，嵌套给 JSON 摘要）。 */
function kvRows(o: Record<string, Object>, hide: string[]): KvRow[] {
  const out: KvRow[] = [];
  for (const key of Object.keys(o)) {
    if (hide.indexOf(key) >= 0) {
      continue;
    }
    const row: KvRow = { key: key, value: displayValue(o[key]) };
    out.push(row);
  }
  return out;
}

function errText(e: Object): string {
  return e instanceof ApiError ? e.userText() : (e as Error).message;
}

@Entry
@Component
struct DevicesPage {
  @State showDrawer: boolean = false;
  @State tab: number = 0;
  @State host: HostSession | null = null;
  @State hosts: HostSession[] = [];
  @State busy: boolean = false;
  // 页签 0：本机连接
  @State statusRows: KvRow[] = [];
  @State statusError: string = '';
  @State statusLoading: boolean = false;
  @State health: Record<string, string> = {};
  @State renaming: boolean = false;
  @State renameDraft: string = '';
  @State addingRoute: boolean = false;
  @State routeDraft: string = '';
  // 页签 1：已配对设备
  @State devices: DeviceRow[] = [];
  @State pairedLoading: boolean = false;
  @State pairedError: string = '';
  private pairedLoaded: boolean = false;
  // 页签 2：中转与局域网
  @State relayLoading: boolean = false;
  @State relayError: string = '';
  @State relayRows: KvRow[] = [];
  @State relayEnabledV: boolean = false;
  @State lanEnabledV: boolean = false;
  @State lanDiscoveryV: boolean = false;
  @State lanPortFixedV: boolean = false;
  @State controlReportV: boolean = false;
  @State relayNameV: string = '';
  @State relayUrlV: string = '';
  @State lanPortV: string = '';
  @State pairingPolicyV: string = '';
  @State ipPolicyV: string = '';
  @State editingKey: string = '';
  @State editDraft: string = '';
  @State resultRows: KvRow[] = [];
  @State resultShown: boolean = false;
  private relayLoaded: boolean = false;
  // 页签 3：收件箱与开关
  @State inboxLoading: boolean = false;
  @State inboxError: string = '';
  @State inboxRoot: string = '';
  @State inboxFiles: number = 0;
  @State inboxBytes: number = 0;
  @State inboxDeletable: number = 0;
  @State inboxDeletableBytes: number = 0;
  @State inboxKeepHours: number = 0;
  @State inboxAutoV: boolean = false;
  @State narrationOn: boolean = false;
  @State narrationError: string = '';
  private inboxLoaded: boolean = false;

  private client: ApiClient | null = null;
  private shown: boolean = false;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    await this.reloadConn();
  }

  onPageShow(): void {
    if (this.shown) {
      void this.reloadConn();
    }
    this.shown = true;
  }

  private hostLabel(h: HostSession): string {
    return h.hostName ? h.hostName : h.instanceId.substring(0, 12);
  }

  /** 重读本地宿主与当前条、重建 client，并刷新宿主状态；远端页签数据失效待重拉。 */
  private async reloadConn(): Promise<void> {
    this.client = await openClient(this.ctx());
    if (!this.client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    this.hosts = await listHostSessions(this.ctx());
    this.host = await loadHostSession(this.ctx());
    this.pairedLoaded = false;
    this.relayLoaded = false;
    this.inboxLoaded = false;
    await this.loadStatus();
    if (this.tab === 1) {
      await this.loadPaired();
    } else if (this.tab === 2) {
      await this.loadRelay();
    } else if (this.tab === 3) {
      await this.loadInbox();
    }
  }

  private async loadStatus(): Promise<void> {
    if (!this.client) {
      return;
    }
    this.statusLoading = true;
    try {
      const s: Record<string, Object> = await this.client.getStatus();
      this.statusRows = kvRows(s,
        ['p2p', 'cloudflare', 'customRoutes', 'forgeCapabilities', 'subagentCapabilities', 'relayUrls']);
      this.statusError = '';
      // 状态里带平台名时补进当前条显示（安卓同口径：本地没有才用状态的）
      if (this.host && !this.host.hostPlatform) {
        const platform: string = strOf(s, 'platform');
        if (platform) {
          const h: HostSession = this.host;
          h.hostPlatform = platform;
          this.host = h;
        }
      }
    } catch (e) {
      this.statusError = errText(e as Object);
      this.statusRows = [];
    } finally {
      this.statusLoading = false;
    }
  }

  private candidates(): CandidateRow[] {
    const out: CandidateRow[] = [];
    if (!this.host) {
      return out;
    }
    for (let i = 0; i < this.host.candidates.length; i++) {
      const c: ConnectCandidate = this.host.candidates[i];
      const row: CandidateRow = { candidate: c, index: i, key: i + ':' + c.url };
      out.push(row);
    }
    return out;
  }

  private async persistHost(): Promise<void> {
    if (!this.host) {
      return;
    }
    await saveHostSession(this.ctx(), this.host);
    this.host = await loadHostSession(this.ctx());
    this.hosts = await listHostSessions(this.ctx());
    this.client = await openClient(this.ctx());
  }

  private async selectCandidate(index: number): Promise<void> {
    if (!this.host || index === this.host.activeCandidate) {
      return;
    }
    this.host.activeCandidate = index;
    await this.persistHost();
  }

  private async removeCandidate(index: number): Promise<void> {
    if (!this.host || this.host.candidates.length <= 1) {
      return;
    }
    const h: HostSession = this.host;
    h.candidates = h.candidates.filter((c: ConnectCandidate, j: number) => j !== index);
    if (h.activeCandidate >= index) {
      h.activeCandidate = Math.max(0, h.activeCandidate - 1);
    }
    await this.persistHost();
  }

  private async probeCandidate(url: string): Promise<void> {
    if (!this.client) {
      return;
    }
    let text: string = T('dv_unreachable');
    try {
      const r: Record<string, Object> = await this.client.getHealth(url);
      if (r['ok'] === true) {
        text = T('dv_reachable');
      }
    } catch (e) {
      text = T('dv_unreachable');
    }
    const next: Record<string, string> = {};
    for (const k of Object.keys(this.health)) {
      next[k] = this.health[k];
    }
    next[url] = text;
    this.health = next;
  }

  private async addRoute(): Promise<void> {
    if (!this.host) {
      return;
    }
    let url: string = this.routeDraft.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    if (!url.startsWith('http')) {
      promptAction.showToast({ message: T('dv_invalid_route') });
      return;
    }
    const c: ConnectCandidate = { url: url, kind: url.startsWith('https') ? 'relay' : 'lan' };
    this.host.candidates = this.host.candidates.concat([c]);
    this.addingRoute = false;
    this.routeDraft = '';
    await this.persistHost();
  }

  /** 用 /connection-info 刷新候选：局域网/直连在前、中转在后，去重，首选保持（设置页同口径）。 */
  private async refreshCandidates(): Promise<void> {
    if (!this.client || !this.host || this.busy) {
      return;
    }
    this.busy = true;
    try {
      const info: ConnectionInfo = await this.client.getConnectionInfo();
      const h: HostSession = this.host;
      const current: string = h.candidates.length > 0 ? h.candidates[h.activeCandidate].url : '';
      const out: ConnectCandidate[] = [];
      const seen: Set<string> = new Set<string>();
      const push = (url: string | undefined, kind: string): void => {
        if (typeof url !== 'string') {
          return;
        }
        let u: string = url.trim();
        while (u.endsWith('/')) {
          u = u.substring(0, u.length - 1);
        }
        if (!u || seen.has(u)) {
          return;
        }
        seen.add(u);
        const c: ConnectCandidate = { url: u, kind: kind === 'relay' ? 'relay' : 'lan' };
        out.push(c);
      };
      if (Array.isArray(info.lanUrls)) {
        for (const u of info.lanUrls) {
          push(u, 'lan');
        }
      }
      push(info.directUrl, 'lan');
      push(info.cloudflareUrl, 'lan');
      if (Array.isArray(info.relayUrls)) {
        for (const u of info.relayUrls) {
          push(u, 'relay');
        }
      }
      push(info.relayUrl, 'relay');
      for (const c of h.candidates) {
        push(c.url, c.kind);
      }
      let active: number = 0;
      for (let i = 0; i < out.length; i++) {
        if (out[i].url === current) {
          active = i;
        }
      }
      h.candidates = out;
      h.activeCandidate = active;
      await this.persistHost();
      promptAction.showToast({ message: T('dv_routes_refreshed') });
    } catch (e) {
      promptAction.showToast({ message: errText(e as Object) });
    } finally {
      this.busy = false;
    }
  }

  private async saveRename(): Promise<void> {
    if (!this.host) {
      return;
    }
    this.host.hostName = this.renameDraft.trim();
    this.renaming = false;
    await this.persistHost();
    promptAction.showToast({ message: T('saved') });
  }

  private async switchHost(h: HostSession): Promise<void> {
    if (this.host && this.host.instanceId === h.instanceId) {
      return;
    }
    const ok: boolean = await setCurrentHost(this.ctx(), h.instanceId);
    if (!ok) {
      promptAction.showToast({ message: T('this_computer_is_no_longer_in_the') });
      await this.reloadConn();
      return;
    }
    promptAction.showToast({ message: TF('switched_to', this.hostLabel(h)) });
    await this.reloadConn();
  }

  private async confirmDialog(title: string, message: string, confirmText: string): Promise<boolean> {
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: title,
        message: message,
        buttons: [
          { text: T('cancel'), color: '#7A7D83' },
          { text: confirmText, color: '#B3261E' }
        ]
      });
      return res.index === 1;
    } catch (e) {
      return false;
    }
  }

  private async deleteHost(h: HostSession): Promise<void> {
    const ok: boolean = await this.confirmDialog(T('remove_this_computer'),
      TF('dv_delete_host_msg', this.hostLabel(h)), T('delete'));
    if (!ok) {
      return;
    }
    const next: HostSession | null = await removeHostSession(this.ctx(), h.instanceId);
    clearHostCache(this.ctx(), h.instanceId);
    if (!next) {
      router.clear();
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    promptAction.showToast({ message: TF('deleted_2', this.hostLabel(h)) });
    await this.reloadConn();
  }

  private async unpair(): Promise<void> {
    if (!this.host) {
      return;
    }
    const ok: boolean = await this.confirmDialog(T('dv_unpair'), T('dv_unpair_msg'), T('dv_unpair'));
    if (!ok) {
      return;
    }
    const target: HostSession = this.host;
    if (this.client) {
      try {
        await this.client.revokeCredential();
      } catch (e) {
        // 尽力而为：宿主没应答也清本地（安卓同口径）
      }
    }
    const next: HostSession | null = await removeHostSession(this.ctx(), target.instanceId);
    clearHostCache(this.ctx(), target.instanceId);
    if (!next) {
      router.clear();
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    await this.reloadConn();
  }

  /* ── 页签 1：已配对设备 ─────────────────────────────────────────── */

  private async loadPaired(): Promise<void> {
    if (!this.client) {
      return;
    }
    this.pairedLoading = true;
    try {
      const d: Record<string, Object> = await this.client.request<Record<string, Object>>(
        'GET', API_PREFIX + '/paired-devices');
      const me: string = this.host ? this.host.deviceId : '';
      const rows: DeviceRow[] = [];
      const raw: Object | undefined = d['devices'];
      if (Array.isArray(raw)) {
        for (const it of raw as Object[]) {
          if (it === null || typeof it !== 'object') {
            continue;
          }
          const dev: Record<string, Object> = it as Record<string, Object>;
          let name: string = strOf(dev, 'name');
          if (!name) {
            name = strOf(dev, 'model');
          }
          if (!name) {
            name = T('dv_device');
          }
          const deviceId: string = strOf(dev, 'deviceId');
          const self: boolean = deviceId === me;
          const parts: string[] = [];
          const platform: string = strOf(dev, 'platform');
          if (platform) {
            parts.push(platform);
          }
          const model: string = strOf(dev, 'model');
          if (model) {
            parts.push(model);
          }
          const ver: string = strOf(dev, 'appVersion');
          if (ver) {
            parts.push('v' + ver);
          }
          const lastSeen: number = numOf(dev, 'lastSeenAt');
          if (lastSeen > 0) {
            parts.push(TF('dv_last_seen', formatTime(lastSeen)));
          }
          const row: DeviceRow = {
            deviceId: deviceId,
            name: name + (self ? T('dv_this_phone') : ''),
            sub: parts.join(' · '),
            self: self
          };
          rows.push(row);
        }
      }
      this.devices = rows;
      this.pairedError = '';
      this.pairedLoaded = true;
    } catch (e) {
      this.pairedError = errText(e as Object);
      this.devices = [];
    } finally {
      this.pairedLoading = false;
    }
  }

  private async revokeDevice(dev: DeviceRow): Promise<void> {
    if (!this.client) {
      return;
    }
    const ok: boolean = await this.confirmDialog(T('dv_revoke_title'),
      TF('dv_revoke_msg', dev.name), T('dv_revoke'));
    if (!ok) {
      return;
    }
    try {
      const body: Record<string, Object> = { 'deviceId': dev.deviceId };
      await this.client.request<Record<string, Object>>(
        'POST', API_PREFIX + '/paired-devices/revoke', { body: body });
      promptAction.showToast({ message: T('dv_revoked') });
      await this.loadPaired();
    } catch (e) {
      promptAction.showToast({ message: errText(e as Object) });
    }
  }

  /* ── 页签 2：中转与局域网 ───────────────────────────────────────── */

  private async loadRelay(): Promise<void> {
    if (!this.client) {
      return;
    }
    this.relayLoading = true;
    try {
      const d: Record<string, Object> = await this.client.request<Record<string, Object>>(
        'GET', API_PREFIX + '/relay/config');
      const inner: Record<string, Object> | null = objOf(d, 'config');
      const c: Record<string, Object> = inner ? inner : d;
      this.relayEnabledV = c['enabled'] === true;
      this.lanEnabledV = c['lanEnabled'] === true;
      this.lanDiscoveryV = c['lanDiscoveryEnabled'] === true;
      this.lanPortFixedV = c['lanPortFixed'] === true;
      this.controlReportV = c['controlReportEnabled'] === true;
      this.relayNameV = displayValue(c['name']);
      this.relayUrlV = displayValue(c['relayUrl']);
      this.lanPortV = displayValue(c['lanPort']);
      this.pairingPolicyV = displayValue(c['pairingPolicy']);
      this.ipPolicyV = displayValue(c['ipVersionPolicy']);
      this.relayRows = kvRows(c, []);
      this.relayError = '';
      this.relayLoaded = true;
    } catch (e) {
      this.relayError = errText(e as Object);
    } finally {
      this.relayLoading = false;
    }
  }

  private async relayToggle(key: string, value: boolean): Promise<void> {
    if (!this.client || this.busy) {
      return;
    }
    this.busy = true;
    try {
      if (key === 'enabled') {
        const body: Record<string, Object> = { 'enabled': value };
        await this.client.request<Record<string, Object>>(
          'POST', API_PREFIX + '/relay/enabled', { body: body });
      } else {
        const body: Record<string, Object> = {};
        body[key] = value;
        await this.client.request<Record<string, Object>>(
          'POST', API_PREFIX + '/relay/config/save', { body: body });
      }
      promptAction.showToast({ message: T('saved') });
      await this.loadRelay();
    } catch (e) {
      promptAction.showToast({ message: errText(e as Object) });
      await this.loadRelay();
    } finally {
      this.busy = false;
    }
  }

  private relayTextValue(key: string): string {
    if (key === 'name') {
      return this.relayNameV;
    }
    if (key === 'relayUrl') {
      return this.relayUrlV;
    }
    if (key === 'lanPort') {
      return this.lanPortV;
    }
    if (key === 'pairingPolicy') {
      return this.pairingPolicyV;
    }
    return this.ipPolicyV;
  }

  private async saveRelayText(): Promise<void> {
    if (!this.client || !this.editingKey) {
      return;
    }
    const key: string = this.editingKey;
    const raw: string = this.editDraft.trim();
    const body: Record<string, Object> = {};
    if (key === 'lanPort') {
      const port: number = parseInt(raw, 10);
      if (isNaN(port)) {
        promptAction.showToast({ message: T('dv_port_number') });
        return;
      }
      body[key] = port;
    } else {
      body[key] = raw;
    }
    this.editingKey = '';
    try {
      await this.client.request<Record<string, Object>>(
        'POST', API_PREFIX + '/relay/config/save', { body: body });
      promptAction.showToast({ message: T('saved') });
      await this.loadRelay();
    } catch (e) {
      promptAction.showToast({ message: errText(e as Object) });
    }
  }

  private async relayAction(kind: string): Promise<void> {
    if (!this.client || this.busy) {
      return;
    }
    this.busy = true;
    try {
      let r: Record<string, Object>;
      if (kind === 'reconnect') {
        r = await this.client.request<Record<string, Object>>('POST', API_PREFIX + '/relay/reconnect');
        promptAction.showToast({ message: T('dv_reconnect_requested') });
      } else if (kind === 'diagnostics') {
        r = await this.client.request<Record<string, Object>>('GET', API_PREFIX + '/relay/diagnostics');
      } else if (kind === 'probe') {
        r = await this.client.request<Record<string, Object>>('POST', API_PREFIX + '/relay/probe');
      } else if (kind === 'check-port') {
        r = await this.client.request<Record<string, Object>>('POST', API_PREFIX + '/relay/check-port');
      } else {
        r = await this.client.request<Record<string, Object>>('POST', API_PREFIX + '/relay/restart-sidecar');
        promptAction.showToast({ message: T('dv_sidecar_restarted') });
      }
      this.resultRows = kvRows(r, []);
      this.resultShown = true;
    } catch (e) {
      promptAction.showToast({ message: errText(e as Object) });
    } finally {
      this.busy = false;
    }
  }

  /* ── 页签 3：收件箱与开关 ───────────────────────────────────────── */

  private async loadInbox(): Promise<void> {
    if (!this.client) {
      return;
    }
    this.inboxLoading = true;
    try {
      const d: Record<string, Object> = await this.client.request<Record<string, Object>>(
        'GET', API_PREFIX + '/inbox/status');
      this.inboxRoot = strOf(d, 'root');
      this.inboxFiles = numOf(d, 'files');
      this.inboxBytes = numOf(d, 'bytes');
      this.inboxDeletable = numOf(d, 'deletableFiles');
      this.inboxDeletableBytes = numOf(d, 'deletableBytes');
      this.inboxKeepHours = numOf(d, 'keepHours');
      this.inboxAutoV = d['autoClear'] === true;
      this.inboxError = '';
      this.inboxLoaded = true;
    } catch (e) {
      this.inboxError = errText(e as Object);
    }
    try {
      const n: Record<string, Object> = await this.client.request<Record<string, Object>>(
        'GET', API_PREFIX + '/narration');
      this.narrationOn = n['enabled'] === true;
      this.narrationError = '';
    } catch (e) {
      this.narrationError = errText(e as Object);
    } finally {
      this.inboxLoading = false;
    }
  }

  private async inboxAuto(value: boolean): Promise<void> {
    if (!this.client) {
      return;
    }
    try {
      const body: Record<string, Object> = { 'enabled': value };
      await this.client.request<Record<string, Object>>(
        'POST', API_PREFIX + '/inbox/auto', { body: body });
      await this.loadInbox();
    } catch (e) {
      promptAction.showToast({ message: errText(e as Object) });
      await this.loadInbox();
    }
  }

  private async clearInbox(): Promise<void> {
    if (!this.client) {
      return;
    }
    const ok: boolean = await this.confirmDialog(T('dv_clean_title'), T('dv_clean_msg'), T('dv_clean'));
    if (!ok) {
      return;
    }
    try {
      const body: Record<string, Object> = { 'confirm': true };
      await this.client.request<Record<string, Object>>(
        'POST', API_PREFIX + '/inbox/clear', { body: body });
      promptAction.showToast({ message: T('dv_cleaned') });
      await this.loadInbox();
    } catch (e) {
      promptAction.showToast({ message: errText(e as Object) });
    }
  }

  private async setNarration(value: boolean): Promise<void> {
    if (!this.client) {
      return;
    }
    try {
      const body: Record<string, Object> = { 'enabled': value };
      await this.client.request<Record<string, Object>>(
        'POST', API_PREFIX + '/narration', { body: body });
      await this.loadInbox();
    } catch (e) {
      promptAction.showToast({ message: errText(e as Object) });
      await this.loadInbox();
    }
  }

  private async pickTab(index: number): Promise<void> {
    this.tab = index;
    if (index === 1 && !this.pairedLoaded) {
      await this.loadPaired();
    } else if (index === 2 && !this.relayLoaded) {
      await this.loadRelay();
    } else if (index === 3 && !this.inboxLoaded) {
      await this.loadInbox();
    }
  }

  private tabLabels(): string[] {
    return [T('dv_tab_connection'), T('dv_tab_paired'), T('dv_tab_relay'), T('dv_tab_inbox')];
  }

  /* ── 构建块 ─────────────────────────────────────────────────────── */

  @Builder
  kvList(rows: KvRow[]) {
    Column() {
      ForEach(rows, (r: KvRow, i: number) => {
        Column() {
          if (i > 0) {
            Divider().color($r('app.color.divider')).margin({ left: Space.L })
          }
          Row() {
            Text(r.key)
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.text_secondary'))
              .layoutWeight(2)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(r.value ? r.value : '—')
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.text_primary'))
              .layoutWeight(3)
              .copyOption(CopyOptions.LocalDevice)
              .margin({ left: Space.M })
          }
          .width('100%')
          .padding({ left: Space.L, right: Space.L, top: Space.M, bottom: Space.M })
        }
      }, (r: KvRow) => 'kv-' + r.key)
    }
    .width('100%')
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
    .margin({ left: Space.PAGE, right: Space.PAGE })
  }

  @Builder
  actionButton(label: string, danger: boolean, onTap: () => void) {
    Text(label)
      .fontSize(FontSize.COMPACT)
      .fontColor(danger ? $r('app.color.danger') : $r('app.color.accent'))
      .backgroundColor($r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .padding({ left: Space.M, right: Space.M, top: 8, bottom: 8 })
      .margin({ right: Space.S, bottom: Space.S })
      .onClick(() => {
        onTap();
      })
  }

  @Builder
  toggleRow(label: string, isOn: boolean, key: string) {
    Row() {
      Text(label)
        .fontSize(FontSize.ROW)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: isOn })
        .selectedColor($r('app.color.accent'))
        .enabled(!this.busy)
        .onChange((on: boolean) => {
          if (on !== isOn) {
            void this.relayToggle(key, on);
          }
        })
    }
    .width('100%')
    .padding({ left: Space.L, right: Space.L, top: Space.S, bottom: Space.S })
  }

  @Builder
  relayTextRow(label: string, key: string) {
    Column() {
      Row() {
        Column() {
          Text(label)
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_primary'))
          Text(this.relayTextValue(key) ? this.relayTextValue(key) : T('dv_not_set'))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: Space.XS })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Text(T('edit'))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            this.editDraft = this.relayTextValue(key);
            this.editingKey = key;
          })
      }
      .width('100%')
      if (this.editingKey === key) {
        Row() {
          TextInput({ text: this.editDraft })
            .type(key === 'lanPort' ? InputType.NUMBER : InputType.Normal)
            .layoutWeight(1)
            .height(Size.INLINE)
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CONTROL)
            .onChange((v: string) => {
              this.editDraft = v;
            })
          Text(T('save'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.accent'))
            .padding(Space.S)
            .onClick(() => {
              void this.saveRelayText();
            })
          Text(T('cancel'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.text_secondary'))
            .padding(Space.S)
            .onClick(() => {
              this.editingKey = '';
            })
        }
        .width('100%')
        .margin({ top: Space.S })
      }
    }
    .width('100%')
    .padding({ left: Space.L, right: Space.L, top: Space.S, bottom: Space.S })
  }

  @Builder
  connectionTab() {
    Column() {
      if (this.host) {
        SectionTitle({ text: T('dv_current_computer') })
        Column() {
          Row() {
            Text(T('name'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.text_secondary'))
              .layoutWeight(2)
            if (this.renaming) {
              Row() {
                TextInput({ text: this.renameDraft, placeholder: T('dv_rename_title') })
                  .layoutWeight(1)
                  .height(Size.INLINE)
                  .backgroundColor($r('app.color.field'))
                  .borderRadius(Radius.CONTROL)
                  .onChange((v: string) => {
                    this.renameDraft = v;
                  })
                Text(T('save'))
                  .fontSize(FontSize.COMPACT)
                  .fontColor($r('app.color.accent'))
                  .padding(Space.S)
                  .onClick(() => {
                    void this.saveRename();
                  })
                Text(T('cancel'))
                  .fontSize(FontSize.COMPACT)
                  .fontColor($r('app.color.text_secondary'))
                  .padding(Space.S)
                  .onClick(() => {
                    this.renaming = false;
                  })
              }
              .layoutWeight(3)
              .margin({ left: Space.M })
            } else {
              Text(this.host.hostName ? this.host.hostName : '—')
                .fontSize(FontSize.COMPACT)
                .fontColor($r('app.color.text_primary'))
                .layoutWeight(3)
                .margin({ left: Space.M })
              Text(T('rename_2'))
                .fontSize(FontSize.SECTION)
                .fontColor($r('app.color.accent'))
                .padding(Space.S)
                .onClick(() => {
                  this.renameDraft = this.host ? this.host.hostName : '';
                  this.renaming = true;
                })
            }
          }
          .width('100%')
          .padding({ left: Space.L, right: Space.L, top: Space.M, bottom: Space.M })
        }
        .width('100%')
        .backgroundColor($r('app.color.surface_raised'))
        .borderRadius(Radius.GROUP)
        .border({ width: 1, color: $r('app.color.card_border') })
        .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
        .margin({ left: Space.PAGE, right: Space.PAGE })
        Blank().height(Space.S)
        this.kvList([
          { key: T('dv_instance_id'), value: this.host.instanceId },
          { key: T('system'), value: this.host.hostPlatform },
          { key: T('device_id'), value: this.host.deviceId },
          {
            key: T('credential_expires'),
            value: this.host.credentialExpiresAt > 0 ? formatTime(this.host.credentialExpiresAt) : '—'
          },
          { key: T('dv_clock_offset'), value: Math.round(this.host.clockOffsetMs) + ' ms' },
          { key: T('protocol'), value: TF('dv_proto_v', this.host.proto) }
        ])

        SectionTitle({ text: T('dv_routes') })
        Row() {
          this.actionButton(T('dv_refresh_routes'), false, () => {
            void this.refreshCandidates();
          })
          this.actionButton(T('dv_add_route'), false, () => {
            this.addingRoute = !this.addingRoute;
          })
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE })
        if (this.addingRoute) {
          Row() {
            TextInput({ text: this.routeDraft, placeholder: T('dv_route_hint') })
              .layoutWeight(1)
              .height(Size.INLINE)
              .backgroundColor($r('app.color.field'))
              .borderRadius(Radius.CONTROL)
              .onChange((v: string) => {
                this.routeDraft = v;
              })
            Text(T('save'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.accent'))
              .padding(Space.S)
              .onClick(() => {
                void this.addRoute();
              })
            Text(T('cancel'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.text_secondary'))
              .padding(Space.S)
              .onClick(() => {
                this.addingRoute = false;
              })
          }
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE })
          .margin({ bottom: Space.S })
        }
        Column() {
          ForEach(this.candidates(), (row: CandidateRow, i: number) => {
            Column() {
              if (i > 0) {
                Divider().color($r('app.color.divider')).margin({ left: Space.L })
              }
              Row() {
                Text(row.index === (this.host ? this.host.activeCandidate : -1) ? '●' : '○')
                  .fontSize(FontSize.BODY)
                  .fontColor($r('app.color.accent'))
                  .width(28)
                  .textAlign(TextAlign.Center)
                Column() {
                  Text(row.candidate.url)
                    .fontSize(FontSize.COMPACT)
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text((row.candidate.kind === 'relay' ? T('dv_relay_route') : T('dv_lan_route')) +
                    (this.health[row.candidate.url] ? ' · ' + this.health[row.candidate.url] : ''))
                    .fontSize(FontSize.CAPTION)
                    .fontColor($r('app.color.text_tertiary'))
                    .margin({ top: Space.XS })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Text(T('dv_probe'))
                  .fontSize(FontSize.SECTION)
                  .fontColor($r('app.color.accent'))
                  .padding(Space.S)
                  .onClick(() => {
                    void this.probeCandidate(row.candidate.url);
                  })
                Text('✕')
                  .fontSize(FontSize.COMPACT)
                  .fontColor($r('app.color.text_tertiary'))
                  .padding(Space.S)
                  .opacity(this.candidates().length > 1 ? 1 : 0.3)
                  .onClick(() => {
                    void this.removeCandidate(row.index);
                  })
              }
              .width('100%')
              .padding({ left: Space.M, right: Space.M, top: Space.M, bottom: Space.M })
              .onClick(() => {
                void this.selectCandidate(row.index);
              })
            }
          }, (row: CandidateRow) => row.key)
        }
        .width('100%')
        .backgroundColor($r('app.color.surface_raised'))
        .borderRadius(Radius.GROUP)
        .border({ width: 1, color: $r('app.color.card_border') })
        .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
        .margin({ left: Space.PAGE, right: Space.PAGE })

        SectionTitle({ text: T('dv_host_status') })
        if (this.statusLoading && this.statusRows.length === 0) {
          Row() {
            LoadingProgress().width(20).height(20).color($r('app.color.text_tertiary'))
            Text(T('loading_3'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.text_secondary'))
              .margin({ left: Space.S })
          }
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE })
        } else if (this.statusError) {
          InfoBanner({
            text: this.statusError, tone: 'error', actionText: T('retry'),
            onAction: () => {
              void this.loadStatus();
            }
          })
        } else {
          this.kvList(this.statusRows)
        }
        Row() {
          this.actionButton(T('refresh'), false, () => {
            void this.loadStatus();
          })
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })

        SectionTitle({ text: TF('dv_paired_computers', this.hosts.length) })
        Column() {
          ForEach(this.hosts, (h: HostSession, i: number) => {
            Column() {
              if (i > 0) {
                Divider().color($r('app.color.divider')).margin({ left: Space.L })
              }
              Row() {
                Text(this.host && h.instanceId === this.host.instanceId ? '●' : '○')
                  .fontSize(FontSize.BODY)
                  .fontColor($r('app.color.accent'))
                  .width(28)
                  .textAlign(TextAlign.Center)
                Text(this.hostLabel(h))
                  .fontSize(FontSize.ROW)
                  .fontColor($r('app.color.text_primary'))
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                if (this.host && h.instanceId === this.host.instanceId) {
                  StatusChip({ text: T('dv_current_mark'), tone: 'ok' })
                }
                Text(T('delete'))
                  .fontSize(FontSize.SECTION)
                  .fontColor($r('app.color.danger'))
                  .padding(Space.S)
                  .onClick(() => {
                    void this.deleteHost(h);
                  })
              }
              .width('100%')
              .padding({ left: Space.M, right: Space.M, top: Space.M, bottom: Space.M })
              .onClick(() => {
                void this.switchHost(h);
              })
            }
          }, (h: HostSession) => h.instanceId)
        }
        .width('100%')
        .backgroundColor($r('app.color.surface_raised'))
        .borderRadius(Radius.GROUP)
        .border({ width: 1, color: $r('app.color.card_border') })
        .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
        .margin({ left: Space.PAGE, right: Space.PAGE })
        Row() {
          this.actionButton(T('pair_another_computer'), false, () => {
            router.pushUrl({ url: 'pages/PairPage' });
          })
          this.actionButton(T('dv_unpair'), true, () => {
            void this.unpair();
          })
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M, bottom: Space.XXL })
      }
    }
    .width('100%')
  }

  @Builder
  pairedTab() {
    Column() {
      Text(T('dv_paired_hint'))
        .fontSize(FontSize.COMPACT)
        .fontColor($r('app.color.text_secondary'))
        .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.M, bottom: Space.S })
      if (this.pairedLoading && this.devices.length === 0) {
        Row() {
          LoadingProgress().width(20).height(20).color($r('app.color.text_tertiary'))
          Text(T('loading_3'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: Space.S })
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE })
      } else if (this.pairedError) {
        InfoBanner({
          text: this.pairedError, tone: 'error', actionText: T('retry'),
          onAction: () => {
            void this.loadPaired();
          }
        })
      } else if (this.devices.length === 0) {
        EmptyState({ glyph: '▭', title: T('dv_no_devices_title'), text: T('dv_no_devices_text') })
      } else {
        Column() {
          ForEach(this.devices, (dev: DeviceRow, i: number) => {
            Column() {
              if (i > 0) {
                Divider().color($r('app.color.divider')).margin({ left: 56 })
              }
              Row() {
                Text('▭')
                  .fontSize(18)
                  .fontColor($r('app.color.accent'))
                  .width(36)
                  .height(36)
                  .textAlign(TextAlign.Center)
                  .borderRadius(Radius.COMPACT)
                  .backgroundColor($r('app.color.accent_surface'))
                Column() {
                  Text(dev.name)
                    .fontSize(FontSize.ROW)
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  if (dev.sub) {
                    Text(dev.sub)
                      .fontSize(FontSize.CAPTION)
                      .fontColor($r('app.color.text_tertiary'))
                      .margin({ top: Space.XS })
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .margin({ left: Space.M })
                if (!dev.self) {
                  Text(T('dv_revoke'))
                    .fontSize(FontSize.COMPACT)
                    .fontColor($r('app.color.danger'))
                    .padding(Space.S)
                    .onClick(() => {
                      void this.revokeDevice(dev);
                    })
                }
              }
              .width('100%')
              .padding({ left: Space.L, right: Space.M, top: Space.M, bottom: Space.M })
            }
          }, (dev: DeviceRow) => dev.deviceId)
        }
        .width('100%')
        .backgroundColor($r('app.color.surface_raised'))
        .borderRadius(Radius.GROUP)
        .border({ width: 1, color: $r('app.color.card_border') })
        .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
        .margin({ left: Space.PAGE, right: Space.PAGE })
      }
      Row() {
        this.actionButton(T('refresh'), false, () => {
          void this.loadPaired();
        })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M, bottom: Space.XXL })
    }
    .width('100%')
  }

  @Builder
  relayTab() {
    Column() {
      Text(T('dv_relay_warn'))
        .fontSize(FontSize.COMPACT)
        .fontColor($r('app.color.warning'))
        .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.M, bottom: Space.S })
      if (this.relayLoading && this.relayRows.length === 0) {
        Row() {
          LoadingProgress().width(20).height(20).color($r('app.color.text_tertiary'))
          Text(T('loading_3'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: Space.S })
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE })
      } else if (this.relayError && this.relayRows.length === 0) {
        InfoBanner({
          text: this.relayError, tone: 'error', actionText: T('retry'),
          onAction: () => {
            void this.loadRelay();
          }
        })
      } else {
        Column() {
          this.toggleRow(T('dv_relay_master'), this.relayEnabledV, 'enabled')
          Divider().color($r('app.color.divider')).margin({ left: Space.L })
          this.relayTextRow(T('dv_relay_name'), 'name')
          Divider().color($r('app.color.divider')).margin({ left: Space.L })
          this.relayTextRow(T('dv_relay_url'), 'relayUrl')
          Divider().color($r('app.color.divider')).margin({ left: Space.L })
          this.toggleRow(T('dv_lan_enabled'), this.lanEnabledV, 'lanEnabled')
          Divider().color($r('app.color.divider')).margin({ left: Space.L })
          this.toggleRow(T('dv_lan_discovery'), this.lanDiscoveryV, 'lanDiscoveryEnabled')
          Divider().color($r('app.color.divider')).margin({ left: Space.L })
          this.toggleRow(T('dv_lan_port_fixed'), this.lanPortFixedV, 'lanPortFixed')
          Divider().color($r('app.color.divider')).margin({ left: Space.L })
          this.relayTextRow(T('dv_lan_port'), 'lanPort')
          Divider().color($r('app.color.divider')).margin({ left: Space.L })
          this.relayTextRow(T('dv_pairing_policy'), 'pairingPolicy')
          Divider().color($r('app.color.divider')).margin({ left: Space.L })
          this.relayTextRow(T('dv_ip_policy'), 'ipVersionPolicy')
          Divider().color($r('app.color.divider')).margin({ left: Space.L })
          this.toggleRow(T('dv_control_report'), this.controlReportV, 'controlReportEnabled')
        }
        .width('100%')
        .padding({ top: Space.S, bottom: Space.S })
        .backgroundColor($r('app.color.surface_raised'))
        .borderRadius(Radius.GROUP)
        .border({ width: 1, color: $r('app.color.card_border') })
        .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
        .margin({ left: Space.PAGE, right: Space.PAGE })
        Flex({ wrap: FlexWrap.Wrap }) {
          this.actionButton(T('reconnect'), false, () => {
            void this.relayAction('reconnect');
          })
          this.actionButton(T('dv_diagnostics'), false, () => {
            void this.relayAction('diagnostics');
          })
          this.actionButton(T('dv_probe_action'), false, () => {
            void this.relayAction('probe');
          })
          this.actionButton(T('dv_check_port'), false, () => {
            void this.relayAction('check-port');
          })
          this.actionButton(T('dv_restart_sidecar'), false, () => {
            void this.relayAction('restart-sidecar');
          })
          this.actionButton(T('refresh'), false, () => {
            void this.loadRelay();
          })
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
        if (this.resultShown) {
          SectionTitle({ text: T('dv_result') })
          this.kvList(this.resultRows)
        }
        SectionTitle({ text: T('dv_full_config') })
        this.kvList(this.relayRows)
        Blank().height(Space.XXL)
      }
    }
    .width('100%')
  }

  @Builder
  inboxTab() {
    Column() {
      SectionTitle({ text: T('dv_inbox_title') })
      if (this.inboxLoading && !this.inboxRoot && !this.inboxError) {
        Row() {
          LoadingProgress().width(20).height(20).color($r('app.color.text_tertiary'))
          Text(T('loading_3'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: Space.S })
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE })
      } else if (this.inboxError) {
        InfoBanner({
          text: this.inboxError, tone: 'error', actionText: T('retry'),
          onAction: () => {
            void this.loadInbox();
          }
        })
      } else {
        this.kvList([
          { key: T('dv_inbox_root'), value: this.inboxRoot },
          {
            key: T('dv_inbox_files'),
            value: TF('dv_inbox_files_v', Math.round(this.inboxFiles), formatSize(this.inboxBytes))
          },
          {
            key: T('dv_inbox_cleanable'),
            value: TF('dv_inbox_files_v', Math.round(this.inboxDeletable),
              formatSize(this.inboxDeletableBytes))
          },
          { key: T('dv_inbox_keep'), value: TF('dv_inbox_keep_v', Math.round(this.inboxKeepHours)) }
        ])
        Row() {
          Text(T('dv_inbox_auto'))
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.inboxAutoV })
            .selectedColor($r('app.color.accent'))
            .onChange((on: boolean) => {
              if (on !== this.inboxAutoV) {
                void this.inboxAuto(on);
              }
            })
        }
        .width('100%')
        .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.M, bottom: Space.S })
        Row() {
          this.actionButton(T('dv_browse'), false, () => {
            router.pushUrl({ url: 'pages/FilesPage', params: { 'path': this.inboxRoot } });
          })
          this.actionButton(T('dv_clean_expired'), false, () => {
            void this.clearInbox();
          })
          this.actionButton(T('refresh'), false, () => {
            void this.loadInbox();
          })
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE })
      }
      SectionTitle({ text: T('dv_narration') })
      if (this.narrationError) {
        Text(this.narrationError)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, bottom: Space.XXL })
      } else {
        Row() {
          Text(T('dv_narration_label'))
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.narrationOn })
            .selectedColor($r('app.color.accent'))
            .onChange((on: boolean) => {
              if (on !== this.narrationOn) {
                void this.setNarration(on);
              }
            })
        }
        .width('100%')
        .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, bottom: Space.XXL })
      }
    }
    .width('100%')
  }

  build() {
    Stack() {
    Column() {
      PageHeader({
        showMenu: true, onMenu: () => { this.showDrawer = true; },
        title: T('dv_title'), subtitle: '', actionText: '',
        onBack: () => {
          router.back();
        }
      })
      Scroll() {
        Row() {
          ForEach(this.tabLabels(), (label: string, i: number) => {
            Text(label)
              .fontSize(FontSize.COMPACT)
              .fontColor(this.tab === i ?
                $r('app.color.text_on_accent') : $r('app.color.text_primary'))
              .backgroundColor(this.tab === i ?
                $r('app.color.accent') : $r('app.color.field'))
              .borderRadius(Radius.CHIP)
              .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
              .margin({ right: Space.S })
              .onClick(() => {
                void this.pickTab(i);
              })
          }, (label: string) => label)
        }
        .padding({ left: Space.PAGE, right: Space.PAGE })
      }
      .width('100%')
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .margin({ top: Space.XS, bottom: Space.S })
      Scroll() {
        Column() {
          if (this.tab === 0) {
            this.connectionTab()
          } else if (this.tab === 1) {
            this.pairedTab()
          } else if (this.tab === 2) {
            this.relayTab()
          } else {
            this.inboxTab()
          }
        }
        .width('100%')
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
      NavDrawerOverlay({ current: 'pages/DevicesPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
