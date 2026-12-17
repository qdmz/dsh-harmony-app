/**
 * 凭据安全卡（1.0.6，对齐安卓 1.0.7 / 1.0.8）：每条凭据可选「只存手机 / 服务器自用 / 两者并存」。
 *  - 手机端：秘密存系统关键资产存储（Vault.ets），进入页面、查看 / 编辑、批准下发前做系统身份认证。
 *  - 服务器端：扩展包凭据库（AES-256-GCM，密钥只在服务器本地），agent 用凭据 MCP 的 fill_login 经 CDP 填表，
 *    密码不进 agent 上下文。
 *  - 「只存手机」：服务器发起请求 → 「审批」标签里出现 → 验证后经加密预览管道一次性下发（只发 6 位 TOTP 码，不发密钥）。
 * 没装扩展包时仍可「只存手机」，并显示安装说明。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import {
  CompanionConn, addMcpToDsh, companionMcpUrl, connectCompanion, jBool, jNum, jStr, mcpAdded
} from '../common/Companion';
import { HostSession } from '../common/Models';
import { loadHostSession } from '../common/Store';
import {
  AuthOutcome, CredSecret, LocalAudit, LocalCred, addLocalAudit, findLocalCredFor, listLocalCreds, localAudit,
  localCredSecret, newCredId, normSite, removeLocalCred, requireDeviceAuth, totpCode, totpValid, upsertLocalCred
} from '../common/Vault';
import { FontSize, MONO_FONT, Radius, Space } from '../common/Design';
import { formatTime } from '../common/Util';
import { CompanionGate, companionDeviceName } from '../components/CompanionGate';
import { EmptyState, InfoBanner, PageHeader, SectionTitle, Tag } from '../components/Ui';

interface CredRowData {
  id: string;
  site: string;
  username: string;
  note: string;
  mode: string;
  totp: boolean;
  local: boolean;
  synced: boolean;
}

interface ModeOption {
  mode: string;
  desc: string;
}

interface TabItem {
  index: number;
  label: string;
}

@Entry
@Component
struct CredentialsPage {
  @State unlocked: boolean = false;
  @State lockNote: string = '';
  @State phase: string = 'connecting';
  @State gateError: string = '';
  @State cdpUp: boolean = true;
  @State local: LocalCred[] = [];
  @State server: Record<string, Object>[] = [];
  @State audit: Record<string, Object>[] = [];
  @State localAuditList: LocalAudit[] = [];
  @State requests: Record<string, Object>[] = [];
  @State mcpOk: boolean = false;
  @State tab: number = 0;
  @State editing: boolean = false;
  @State editId: string = '';
  @State fSite: string = '';
  @State fUser: string = '';
  @State fPass: string = '';
  @State fTotp: string = '';
  @State fNote: string = '';
  @State fMode: string = 'both';
  @State passKnown: boolean = true;
  @State showPass: boolean = false;
  @State totpNow: string = '';
  @State busy: boolean = false;
  @State reqBusy: string = '';
  private api: ApiClient | null = null;
  private conn: CompanionConn | null = null;
  private instanceId: string = '';
  private timer: number = -1;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const session: HostSession | null = await loadHostSession(this.ctx());
    this.api = await openClient(this.ctx());
    if (!this.api || !session) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    this.instanceId = session.instanceId;
    await this.unlock();
    void this.connect();
    this.timer = setInterval(() => {
      if (this.unlocked && this.tab === 1 && this.phase === 'ready') {
        void this.loadRequests();
      }
    }, 3000);
  }

  aboutToDisappear(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  async unlock(): Promise<void> {
    const r: AuthOutcome = await requireDeviceAuth('打开凭据安全卡');
    if (r.ok) {
      this.unlocked = true;
      if (r.note) {
        promptAction.showToast({ message: r.note });
      }
      await this.loadLocal();
    } else {
      this.lockNote = r.note;
    }
  }

  async loadLocal(): Promise<void> {
    this.local = await listLocalCreds(this.ctx());
    this.localAuditList = await localAudit(this.ctx());
  }

  async connect(): Promise<void> {
    if (!this.api) {
      return;
    }
    this.phase = 'connecting';
    const c: CompanionConn = await connectCompanion(this.api, this.instanceId, companionDeviceName());
    this.conn = c;
    this.gateError = c.error;
    this.phase = c.phase;
    this.cdpUp = c.status ? c.status.browserCdp : true;
    if (c.phase === 'ready') {
      await this.reload();
    }
  }

  async reload(): Promise<void> {
    if (!this.conn || !this.conn.client || !this.api) {
      return;
    }
    try {
      this.server = await this.conn.client.credentials();
      this.audit = await this.conn.client.audit(200);
      try {
        this.mcpOk = mcpAdded(await this.api.getHostSettings(), 'credentials', companionMcpUrl('credentials'));
      } catch (e) {
        this.mcpOk = false;
      }
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
    }
  }

  async loadRequests(): Promise<void> {
    if (!this.conn || !this.conn.client) {
      return;
    }
    try {
      this.requests = await this.conn.client.requests();
    } catch (e) {
      // 下一轮
    }
  }

  async addMcp(): Promise<void> {
    if (!this.api) {
      return;
    }
    try {
      const err: string | null = await addMcpToDsh(this.api, 'credentials', companionMcpUrl('credentials'),
        'sudo dsh-companion register-dsh credentials');
      promptAction.showToast({ message: err ? err : '已加到 DSH，新会话里可用' });
      await this.reload();
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
    }
  }

  private rows(): CredRowData[] {
    const out: CredRowData[] = [];
    const sorted: LocalCred[] = this.local.slice().sort((a: LocalCred, b: LocalCred) => a.site.localeCompare(b.site));
    for (const c of sorted) {
      let onServer: Record<string, Object> | null = null;
      for (const s of this.server) {
        if (jStr(s, 'id') === c.id) {
          onServer = s;
        }
      }
      const r: CredRowData = {
        id: c.id, site: c.site, username: c.username, note: c.note, mode: c.mode,
        totp: onServer !== null && jBool(onServer, 'hasTotp'), local: true,
        synced: c.mode === 'phone' || onServer !== null || this.phase !== 'ready'
      };
      out.push(r);
    }
    return out;
  }

  private serverOnly(): CredRowData[] {
    const out: CredRowData[] = [];
    for (const s of this.server) {
      const id: string = jStr(s, 'id');
      if (this.local.some((c: LocalCred) => c.id === id)) {
        continue;
      }
      const r: CredRowData = {
        id: id, site: jStr(s, 'site'), username: jStr(s, 'username'), note: jStr(s, 'note'), mode: jStr(s, 'mode'),
        totp: jBool(s, 'hasTotp'), local: false, synced: true
      };
      out.push(r);
    }
    return out;
  }

  private modeLabel(m: string): string {
    if (m === 'phone') {
      return '只存手机';
    }
    if (m === 'server') {
      return '服务器自用';
    }
    return '两者并存';
  }

  private modeOptions(): ModeOption[] {
    const a: ModeOption = { mode: 'phone', desc: '只存手机：agent 需要时你在手机上批准，一次性下发，服务器不落盘' };
    const b: ModeOption = { mode: 'server', desc: '服务器自用：加密存服务器，agent 可自动用；手机只留站点和用户名' };
    const c: ModeOption = { mode: 'both', desc: '两者并存：两边都有，默认服务器自动用' };
    return [a, b, c];
  }

  private tabs(): TabItem[] {
    const a: TabItem = { index: 0, label: '凭据' };
    const b: TabItem = { index: 1, label: '审批' + (this.requests.length > 0 ? ` ${this.requests.length}` : '') };
    const c: TabItem = { index: 2, label: '审计' };
    return [a, b, c];
  }

  /* ── 编辑 ── */

  private newCred(): void {
    this.editId = '';
    this.fSite = '';
    this.fUser = '';
    this.fPass = '';
    this.fTotp = '';
    this.fNote = '';
    this.fMode = this.phase === 'ready' ? 'both' : 'phone';
    this.passKnown = true;
    this.showPass = false;
    this.totpNow = '';
    this.editing = true;
  }

  async openEdit(r: CredRowData): Promise<void> {
    const a: AuthOutcome = await requireDeviceAuth(`查看或编辑 ${r.site} 的凭据`);
    if (!a.ok) {
      promptAction.showToast({ message: a.note });
      return;
    }
    this.editId = r.id;
    this.fSite = r.site;
    this.fUser = r.username;
    this.fNote = r.note;
    this.fMode = r.mode ? r.mode : 'both';
    this.showPass = false;
    const sec: CredSecret | null = r.local ? await localCredSecret(r.id) : null;
    this.fPass = sec ? sec.password : '';
    this.fTotp = sec ? sec.totp : '';
    this.passKnown = sec !== null;
    await this.refreshTotp();
    this.editing = true;
  }

  async refreshTotp(): Promise<void> {
    this.totpNow = this.fTotp && totpValid(this.fTotp) ? await totpCode(this.fTotp) : '';
  }

  private canSave(): boolean {
    return !this.busy && normSite(this.fSite) !== '' && (this.fTotp === '' || totpValid(this.fTotp)) &&
      (this.phase === 'ready' || this.fMode === 'phone');
  }

  async save(): Promise<void> {
    const id: string = this.editId ? this.editId : newCredId();
    const site: string = normSite(this.fSite);
    const c: LocalCred = { id: id, site: site, username: this.fUser.trim(), note: this.fNote.trim(), mode: this.fMode };
    // 服务器上已有、手机不知道密码时，留空 = 不改（null）
    const password: string | null = this.fPass === '' && !this.passKnown ? null : this.fPass;
    const totp: string | null = this.fTotp === '' && !this.passKnown ? null : this.fTotp;
    this.busy = true;
    try {
      const secret: CredSecret = { password: password !== null ? password : '', totp: totp !== null ? totp : '' };
      await upsertLocalCred(this.ctx(), c, c.mode === 'server' ? null : secret);
      if (this.conn && this.conn.client) {
        await this.conn.client.saveCredential(id, site, c.username, c.mode === 'phone' ? null : password,
          c.mode === 'phone' ? null : totp, c.note, c.mode);
        promptAction.showToast({ message: '已保存' });
      } else if (c.mode !== 'phone') {
        promptAction.showToast({ message: '已存到手机；扩展包未连接，服务器端稍后再同步' });
      } else {
        promptAction.showToast({ message: '已保存' });
      }
      this.editing = false;
      await this.loadLocal();
      await this.reload();
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
    }
    this.busy = false;
  }

  async remove(): Promise<void> {
    try {
      const r: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: '删除凭据？', message: '手机和服务器上的这条凭据都会删除。',
        buttons: [{ text: '取消', color: '#7A7C8B' }, { text: '删除', color: '#BA1A1A' }]
      });
      if (r.index !== 1) {
        return;
      }
    } catch (e) {
      return;
    }
    const id: string = this.editId;
    await removeLocalCred(this.ctx(), id);
    try {
      if (this.conn && this.conn.client) {
        await this.conn.client.deleteCredential(id);
      }
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
    }
    this.editing = false;
    await this.loadLocal();
    await this.reload();
  }

  /* ── 审批 ── */

  async approve(r: Record<string, Object>): Promise<void> {
    if (!this.conn || !this.conn.client) {
      return;
    }
    const cred: LocalCred | null = await findLocalCredFor(this.ctx(), jStr(r, 'site'), jStr(r, 'username'));
    if (!cred) {
      promptAction.showToast({ message: '这台手机上没有这个站点的凭据' });
      return;
    }
    const a: AuthOutcome = await requireDeviceAuth(`批准把 ${jStr(r, 'site')} 的密码发给服务器浏览器`);
    if (!a.ok) {
      promptAction.showToast({ message: a.note });
      return;
    }
    this.reqBusy = jStr(r, 'id');
    try {
      const sec: CredSecret | null = await localCredSecret(cred.id);
      const code: string = sec && sec.totp ? await totpCode(sec.totp) : '';
      await this.conn.client.respond(jStr(r, 'id'), true, cred.username, sec ? sec.password : '', code ? code : null);
      await addLocalAudit(this.ctx(), { at: Date.now(), site: jStr(r, 'site'), purpose: jStr(r, 'purpose'), result: 'approved' });
      promptAction.showToast({ message: '已批准' });
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
    }
    this.reqBusy = '';
    this.requests = this.requests.filter((x: Record<string, Object>) => jStr(x, 'id') !== jStr(r, 'id'));
    this.localAuditList = await localAudit(this.ctx());
  }

  async deny(r: Record<string, Object>): Promise<void> {
    if (!this.conn || !this.conn.client) {
      return;
    }
    this.reqBusy = jStr(r, 'id');
    try {
      await this.conn.client.respond(jStr(r, 'id'), false, null, null, null);
    } catch (e) {
      // 已超时等
    }
    await addLocalAudit(this.ctx(), { at: Date.now(), site: jStr(r, 'site'), purpose: jStr(r, 'purpose'), result: 'denied' });
    this.reqBusy = '';
    this.requests = this.requests.filter((x: Record<string, Object>) => jStr(x, 'id') !== jStr(r, 'id'));
    this.localAuditList = await localAudit(this.ctx());
  }

  private auditLine(a: Record<string, Object>): string {
    const parts: string[] = [jStr(a, 'result') || jStr(a, 'action'), jStr(a, 'via'), jStr(a, 'purpose'), jStr(a, 'detail')];
    return parts.filter((x: string) => !!x).join(' · ');
  }

  /* ── 构建 ── */

  @Builder
  credRow(r: CredRowData) {
    Row({ space: Space.XS }) {
      Text(r.mode === 'phone' ? '▯' : (r.mode === 'server' ? '▤' : '⚿'))
        .fontSize(18)
        .fontColor($r('app.color.accent'))
        .width(40)
        .height(40)
        .textAlign(TextAlign.Center)
        .borderRadius(12)
        .backgroundColor($r('app.color.accent_surface'))
      Column() {
        Text(r.site).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_primary'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text((r.username ? r.username : '—') + (!r.synced ? ' · 未同步到服务器' : (r.note ? ' · ' + r.note : '')))
          .fontSize(FontSize.SECTION)
          .fontColor(!r.synced ? $r('app.color.warning') : $r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: Space.M })
      if (r.totp) {
        Tag({ text: '2FA' })
      }
      Tag({ text: this.modeLabel(r.mode) })
    }
    .width('100%')
    .padding(Space.M)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XS, bottom: Space.XS })
    .onClick(() => {
      void this.openEdit(r);
    })
  }

  @Builder
  listTab() {
    Column() {
      if (this.phase === 'ready') {
        if (this.mcpOk) {
          InfoBanner({
            text: '凭据 MCP 已加到 DSH（服务器名 credentials）：agent 用 list_sites 查看站点、fill_login 在服务器浏览器里登录，看不到密码。',
            tone: 'ok'
          })
        } else {
          InfoBanner({
            text: '把凭据 MCP 加到 DSH 后，agent 才能用这些凭据自动登录（需要服务器浏览器模块）。', tone: 'warn',
            actionText: '加到 DSH', onAction: () => {
              void this.addMcp();
            }
          })
        }
        if (!this.cdpUp) {
          InfoBanner({ text: '服务器浏览器没有运行：fill_login 需要它（扩展包 --browser 模块）。凭据仍可保存。', tone: 'warn' })
        }
      } else if (this.phase === 'connecting') {
        InfoBanner({ text: '正在经加密预览管道连接扩展包…', tone: 'info' })
      } else {
        InfoBanner({ text: '服务器未装扩展包（或连不上）：现在只能「只存手机」，agent 无法使用。安装命令见下方。', tone: 'warn' })
      }
      if (this.rows().length === 0 && this.serverOnly().length === 0) {
        EmptyState({ glyph: '⚿', title: '还没有凭据', text: '点右上角「添加」，选保存位置：只存手机 / 服务器自用 / 两者并存。' })
      }
      ForEach(this.rows(), (r: CredRowData) => {
        this.credRow(r)
      }, (r: CredRowData) => 'l' + r.id + r.site + r.username + r.mode + r.synced + r.totp)
      if (this.serverOnly().length > 0) {
        SectionTitle({ text: '只在服务器上（别的手机添加或本机重装前）' })
        ForEach(this.serverOnly(), (r: CredRowData) => {
          this.credRow(r)
        }, (r: CredRowData) => 's' + r.id + r.site + r.username + r.mode)
      }
      if (this.phase === 'not-installed' || this.phase === 'failed' || this.phase === 'needs-pairing') {
        Column() {
          CompanionGate({
            phase: this.phase, error: this.gateError, feature: '凭据（服务器端）', modules: ['credentials', 'browser'],
            onRetry: () => {
              void this.connect();
            }
          })
        }
        .height(900)
      }
    }
    .width('100%')
    .padding({ bottom: Space.XXL })
  }

  @Builder
  requestsTab() {
    Column() {
      InfoBanner({
        text: 'agent 调用 fill_login 用到「只存手机」的凭据时，请求出现在这里（3 秒刷新）。批准后密码经端到端加密管道一次性下发，' +
          '服务器不保存；TOTP 只发当前 6 位码。',
        tone: 'info'
      })
      if (this.phase !== 'ready') {
        EmptyState({ glyph: '⚿', title: '扩展包未连接', text: '' })
      } else if (this.requests.length === 0) {
        EmptyState({ glyph: '✓', title: '没有待批准的请求', text: '' })
      }
      ForEach(this.requests, (r: Record<string, Object>) => {
        Column() {
          Text('agent 请求登录 ' + jStr(r, 'site')).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary')).width('100%')
          if (jStr(r, 'username')) {
            Text('账号：' + jStr(r, 'username')).fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary')).width('100%')
          }
          Text('用途：' + (jStr(r, 'purpose') ? jStr(r, 'purpose') : '（未说明）')).fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_secondary')).width('100%')
          Row({ space: Space.S }) {
            Button('批准')
              .fontSize(FontSize.ROW)
              .enabled(this.reqBusy === '')
              .backgroundColor($r('app.color.accent'))
              .fontColor($r('app.color.text_on_accent'))
              .onClick(() => {
                void this.approve(r);
              })
            Button('拒绝')
              .fontSize(FontSize.ROW)
              .enabled(this.reqBusy === '')
              .backgroundColor($r('app.color.danger_surface'))
              .fontColor($r('app.color.danger'))
              .onClick(() => {
                void this.deny(r);
              })
          }
          .width('100%')
          .margin({ top: Space.S })
        }
        .padding(Space.M)
        .backgroundColor($r('app.color.surface_raised'))
        .borderRadius(Radius.GROUP)
        .border({ width: 1, color: $r('app.color.card_border') })
        .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XS, bottom: Space.XS })
      }, (r: Record<string, Object>) => jStr(r, 'id') + (this.reqBusy === jStr(r, 'id')))
    }
    .width('100%')
    .padding({ bottom: Space.XXL })
  }

  @Builder
  auditTab() {
    Column() {
      InfoBanner({ text: '审计只记录时间、站点、用途和结果，不含密码。', tone: 'info' })
      if (this.audit.length > 0) {
        SectionTitle({ text: '服务器' })
        ForEach(this.audit, (a: Record<string, Object>, i: number) => {
          Column() {
            Row() {
              Text(jStr(a, 'kind') + ' · ' + (jStr(a, 'site') || jStr(a, 'connector') || jStr(a, 'device')))
                .fontSize(FontSize.ROW).fontColor($r('app.color.text_primary')).layoutWeight(1).maxLines(1)
              Text(formatTime(jNum(a, 'at', 0))).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
            }
            .width('100%')
            Text(this.auditLine(a))
              .fontSize(FontSize.CAPTION).fontColor($r('app.color.text_secondary')).maxLines(2).width('100%')
          }
          .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.S, bottom: Space.S })
        }, (a: Record<string, Object>, i: number) => 'a' + i + jNum(a, 'at', 0))
      }
      if (this.localAuditList.length > 0) {
        SectionTitle({ text: '本机（手机批准记录）' })
        ForEach(this.localAuditList, (a: LocalAudit, i: number) => {
          Row() {
            Column() {
              Text(a.site).fontSize(FontSize.ROW).fontColor($r('app.color.text_primary'))
              Text([a.result === 'approved' ? '已批准' : '已拒绝', a.purpose].filter((x: string) => !!x).join(' · '))
                .fontSize(FontSize.CAPTION).fontColor($r('app.color.text_secondary'))
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Text(formatTime(a.at)).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
          }
          .width('100%')
          .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.S, bottom: Space.S })
        }, (a: LocalAudit, i: number) => 'la' + i + a.at)
      }
      if (this.audit.length === 0 && this.localAuditList.length === 0) {
        EmptyState({ glyph: '≡', title: '还没有记录', text: '' })
      }
    }
    .width('100%')
    .padding({ bottom: Space.XXL })
  }

  @Builder
  editor() {
    Column() {
      Column() {
        Text(this.editId ? this.fSite : '添加凭据').fontSize(FontSize.HEADER).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary')).width('100%')
        Scroll() {
          Column() {
            TextInput({ text: this.fSite, placeholder: '站点域名（如 github.com）' })
              .margin({ top: Space.S })
              .onChange((v: string) => {
                this.fSite = v;
              })
            TextInput({ text: this.fUser, placeholder: '用户名 / 邮箱' })
              .margin({ top: Space.S })
              .onChange((v: string) => {
                this.fUser = v;
              })
            Row({ space: Space.XS }) {
              TextInput({ text: this.fPass, placeholder: this.passKnown ? '密码' : '密码（服务器上已有，留空不改）' })
                .type(this.showPass ? InputType.Normal : InputType.Password)
                .layoutWeight(1)
                .onChange((v: string) => {
                  this.fPass = v;
                })
              Text(this.showPass ? '隐藏' : '显示').fontSize(FontSize.SECTION).fontColor($r('app.color.accent'))
                .onClick(() => {
                  this.showPass = !this.showPass;
                })
            }
            .margin({ top: Space.S })
            TextInput({ text: this.fTotp, placeholder: 'TOTP 密钥（可选，Base32 或 otpauth://）' })
              .type(this.showPass ? InputType.Normal : InputType.Password)
              .margin({ top: Space.S })
              .onChange((v: string) => {
                this.fTotp = v.trim();
                void this.refreshTotp();
              })
            if (this.fTotp && !totpValid(this.fTotp)) {
              Text('TOTP 密钥格式不对').fontSize(FontSize.CAPTION).fontColor($r('app.color.danger')).width('100%')
            } else if (this.totpNow) {
              Text('当前验证码 ' + this.totpNow).fontSize(FontSize.CAPTION).fontFamily(MONO_FONT)
                .fontColor($r('app.color.success')).width('100%')
            }
            TextInput({ text: this.fNote, placeholder: '备注' })
              .margin({ top: Space.S })
              .onChange((v: string) => {
                this.fNote = v;
              })
            Text('保存位置').fontSize(FontSize.SECTION).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_primary'))
              .margin({ top: Space.M }).width('100%')
            ForEach(this.modeOptions(), (m: ModeOption) => {
              Row() {
                Radio({ value: m.mode, group: 'credMode' })
                  .checked(this.fMode === m.mode)
                  .onChange((on: boolean) => {
                    if (on) {
                      this.fMode = m.mode;
                    }
                  })
                Text(m.desc).fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary')).layoutWeight(1)
              }
              .width('100%')
              .onClick(() => {
                this.fMode = m.mode;
              })
            }, (m: ModeOption) => m.mode + (this.fMode === m.mode))
            if (this.phase !== 'ready' && this.fMode !== 'phone') {
              Text('扩展包未连接：服务器端暂时无法保存。').fontSize(FontSize.CAPTION).fontColor($r('app.color.danger')).width('100%')
            }
            if (this.editId) {
              Text('删除这条凭据（手机和服务器）').fontSize(FontSize.SECTION).fontColor($r('app.color.danger'))
                .margin({ top: Space.M }).width('100%')
                .onClick(() => {
                  void this.remove();
                })
            }
          }
          .width('100%')
        }
        .constraintSize({ maxHeight: 480 })
        Row({ space: Space.S }) {
          Blank()
          Button('取消')
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.field'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => {
              this.editing = false;
            })
          Button(this.busy ? '保存中…' : '保存')
            .fontSize(FontSize.ROW)
            .enabled(this.canSave())
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .onClick(() => {
              void this.save();
            })
        }
        .width('100%')
        .margin({ top: Space.M })
      }
      .padding(Space.L)
      .backgroundColor($r('app.color.surface_raised'))
      .borderRadius(Radius.SHEET)
      .width('92%')
      .onClick(() => {
        // 吞掉点击
      })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
  }

  build() {
    Stack() {
      Column() {
        PageHeader({
          title: '凭据', subtitle: '密码不经过 AI · 系统身份认证保护',
          actionText: this.unlocked && this.tab === 0 ? '添加' : '刷新',
          onBack: () => {
            router.back();
          },
          onAction: () => {
            if (this.unlocked && this.tab === 0) {
              this.newCred();
            } else if (this.phase === 'ready') {
              void this.reload();
              void this.loadRequests();
            } else {
              void this.connect();
            }
          }
        })
        if (!this.unlocked) {
          Column() {
            EmptyState({ glyph: '⚿', title: '凭据已锁定', text: this.lockNote ? this.lockNote : '凭据受系统锁屏 / 生物识别保护，验证后才能查看。' })
            Button('验证后查看')
              .fontSize(FontSize.ROW)
              .backgroundColor($r('app.color.accent'))
              .fontColor($r('app.color.text_on_accent'))
              .onClick(() => {
                void this.unlock();
              })
          }
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          Row() {
            ForEach(this.tabs(), (t: TabItem) => {
              Column() {
                Text(t.label)
                  .fontSize(FontSize.ROW)
                  .fontWeight(this.tab === t.index ? FontWeight.Medium : FontWeight.Normal)
                  .fontColor(this.tab === t.index ? $r('app.color.accent') : $r('app.color.text_secondary'))
                  .padding({ top: Space.S, bottom: Space.S })
                Row().width(28).height(2).borderRadius(1)
                  .backgroundColor(this.tab === t.index ? $r('app.color.accent') : Color.Transparent)
              }
              .layoutWeight(1)
              .onClick(() => {
                this.tab = t.index;
                if (t.index === 1) {
                  void this.loadRequests();
                }
              })
            }, (t: TabItem) => t.label + (this.tab === t.index))
          }
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE })
          Scroll() {
            Column() {
              if (this.tab === 0) {
                this.listTab()
              } else if (this.tab === 1) {
                this.requestsTab()
              } else {
                this.auditTab()
              }
            }
            .width('100%')
          }
          .layoutWeight(1)
          .align(Alignment.Top)
          .scrollBar(BarState.Off)
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.bg_subtle'))

      if (this.editing) {
        this.editor()
      }
    }
    .width('100%')
    .height('100%')
  }
}
