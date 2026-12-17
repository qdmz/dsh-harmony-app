/**
 * 连接器（1.0.6，对齐安卓 1.0.7）：在服务器上运行、给 DSH agent 用的 MCP。
 * GitHub（token）、Gmail / Google Drive（自建 OAuth 客户端）、阿里云盘（开放平台扫码）。
 * 秘密只存扩展包凭据库（服务器本地加密），手机不存；每个连接器是 127.0.0.1:8932/mcp/<id>，一键加到 DSH。
 * 没装扩展包时显示安装说明（CompanionGate）。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import {
  CompanionConn, HUB_PORT, addMcpToDsh, companionMcpUrl, connectCompanion, jBool, jObj, jStr, mcpAdded
} from '../common/Companion';
import { HostSession, HostSettingsInfo } from '../common/Models';
import { loadHostSession } from '../common/Store';
import { FontSize, MONO_FONT, Radius, Space } from '../common/Design';
import { copyText, openLinkOrCopy } from '../common/Util';
import { CompanionGate, companionDeviceName } from '../components/CompanionGate';
import { InfoBanner, PageHeader, SectionTitle, StatusChip } from '../components/Ui';

@Entry
@Component
struct ConnectorsPage {
  @State phase: string = 'connecting';
  @State gateError: string = '';
  @State rows: Record<string, Object>[] = [];
  @State settings: HostSettingsInfo | null = null;
  @State busyId: string = '';
  @State dlg: Record<string, Object> | null = null;
  @State stage: string = '';
  @State fa: string = '';
  @State fb: string = '';
  @State fc: string = '';
  @State dlgBusy: boolean = false;
  @State authUrl: string = '';
  @State qr: string = '';
  @State pollStatus: string = '';
  private api: ApiClient | null = null;
  private conn: CompanionConn | null = null;
  private instanceId: string = '';
  private pollTimer: number = -1;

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
    await this.connect();
  }

  aboutToDisappear(): void {
    this.stopPoll();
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
    if (c.phase === 'ready') {
      await this.reload();
    }
  }

  async reload(): Promise<void> {
    if (!this.conn || !this.conn.client || !this.api) {
      return;
    }
    try {
      this.rows = await this.conn.client.connectors();
      try {
        this.settings = await this.api.getHostSettings();
      } catch (e) {
        this.settings = null;
      }
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
    }
  }

  async action(id: string, act: string, okMsg: string, body: Record<string, Object>): Promise<Record<string, Object> | null> {
    if (!this.conn || !this.conn.client) {
      return null;
    }
    this.busyId = id;
    let r: Record<string, Object> | null = null;
    try {
      r = await this.conn.client.connector(id, act, body);
      if (okMsg) {
        promptAction.showToast({ message: okMsg });
      }
      await this.reload();
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
    }
    this.busyId = '';
    return r;
  }

  async test(id: string): Promise<void> {
    const r: Record<string, Object> | null = await this.action(id, 'test', '', {});
    if (r) {
      promptAction.showToast({ message: '测试通过 ' + jStr(r, 'account') });
    }
  }

  async addToDsh(r: Record<string, Object>): Promise<void> {
    if (!this.api) {
      return;
    }
    const id: string = jStr(r, 'id');
    const name: string = jStr(r, 'mcpName') || id;
    const url: string = jStr(r, 'mcpUrl') || companionMcpUrl(id);
    try {
      const err: string | null = await addMcpToDsh(this.api, name, url, `sudo dsh-companion register-dsh ${name}`);
      promptAction.showToast({ message: err ? err : '已加到 DSH，新会话里可用' });
      await this.reload();
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
    }
  }

  private isAdded(r: Record<string, Object>): boolean {
    const id: string = jStr(r, 'id');
    return mcpAdded(this.settings, jStr(r, 'mcpName') || id, jStr(r, 'mcpUrl') || companionMcpUrl(id));
  }

  private icon(id: string): string {
    if (id === 'github') {
      return '⌥';
    }
    if (id === 'gmail') {
      return '✉';
    }
    if (id === 'gdrive') {
      return '☁';
    }
    return '◎';
  }

  /* ── 连接对话 ── */

  private openDialog(r: Record<string, Object>): void {
    const id: string = jStr(r, 'id');
    this.dlg = r;
    this.fa = '';
    this.fb = '';
    this.fc = '';
    this.authUrl = '';
    this.qr = '';
    this.pollStatus = '';
    if (id === 'github') {
      this.stage = 'token';
    } else {
      this.stage = jBool(r, 'needsClient') ? 'client' : 'auth';
    }
  }

  private closeDialog(): void {
    this.stopPoll();
    this.dlg = null;
    void this.reload();
  }

  private dlgId(): string {
    return jStr(this.dlg, 'id');
  }

  private isGoogle(): boolean {
    return this.dlgId() === 'gmail' || this.dlgId() === 'gdrive';
  }

  async run(act: string, body: Record<string, Object>): Promise<Record<string, Object> | null> {
    if (!this.conn || !this.conn.client) {
      return null;
    }
    this.dlgBusy = true;
    try {
      return await this.conn.client.connector(this.dlgId(), act, body);
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
      return null;
    } finally {
      this.dlgBusy = false;
    }
  }

  private stopPoll(): void {
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private startAliPoll(): void {
    this.stopPoll();
    this.pollTimer = setInterval(() => {
      void this.aliPoll();
    }, 2500);
  }

  async aliPoll(): Promise<void> {
    if (!this.conn || !this.conn.client || !this.dlg) {
      this.stopPoll();
      return;
    }
    try {
      const res: Record<string, Object> = await this.conn.client.connector(this.dlgId(), 'auth/poll', {});
      this.pollStatus = jStr(res, 'status');
      if (jBool(res, 'connected')) {
        promptAction.showToast({ message: '阿里云盘已连接' });
        this.closeDialog();
        return;
      }
      if (this.pollStatus === 'QRCodeExpired') {
        this.stopPoll();
      }
    } catch (e) {
      this.pollStatus = (e as Error).message;
      this.stopPoll();
    }
  }

  async confirm(): Promise<void> {
    const id: string = this.dlgId();
    if (id === 'github') {
      const res: Record<string, Object> | null = await this.run('configure', { 'token': this.fa });
      if (res) {
        promptAction.showToast({ message: '已连接 ' + jStr(jObj(res, 'connector'), 'account') });
        this.closeDialog();
      }
      return;
    }
    if (this.isGoogle() && this.stage === 'client') {
      const res: Record<string, Object> | null = await this.run('configure', { 'clientId': this.fa, 'clientSecret': this.fb });
      if (res) {
        this.stage = 'auth';
      }
      return;
    }
    if (this.isGoogle() && this.authUrl) {
      const res: Record<string, Object> | null = await this.run('auth/finish', { 'redirectUrl': this.fc });
      if (res) {
        promptAction.showToast({ message: '已授权 ' + jStr(res, 'account') });
        this.closeDialog();
      }
      return;
    }
    if (id === 'aliyundrive' && this.stage === 'client') {
      const body: Record<string, Object> = { 'clientId': this.fa };
      if (this.fb) {
        body['clientSecret'] = this.fb;
      }
      if (this.fc) {
        body['refreshToken'] = this.fc;
      }
      const res: Record<string, Object> | null = await this.run('configure', body);
      if (res) {
        if (jBool(res, 'ok')) {
          promptAction.showToast({ message: '阿里云盘已连接' });
          this.closeDialog();
        } else {
          this.stage = 'auth';
        }
      }
      return;
    }
    this.closeDialog();
  }

  private confirmText(): string {
    if (this.dlgId() === 'github') {
      return '连接';
    }
    if (this.stage === 'client') {
      return '下一步';
    }
    if (this.isGoogle() && this.authUrl) {
      return '完成授权';
    }
    return '关闭';
  }

  private confirmEnabled(): boolean {
    if (this.dlgBusy) {
      return false;
    }
    if (this.dlgId() === 'github' || this.stage === 'client') {
      return this.fa.trim() !== '';
    }
    if (this.isGoogle() && this.authUrl) {
      return this.fc.indexOf('code=') >= 0;
    }
    return true;
  }

  async googleServerAuth(): Promise<void> {
    const res: Record<string, Object> | null = await this.run('auth/start', { 'openInServerBrowser': true });
    if (!res) {
      return;
    }
    if (jBool(res, 'openedInServerBrowser')) {
      promptAction.showToast({ message: '已在服务器浏览器打开授权页' });
      this.dlg = null;
      router.pushUrl({ url: 'pages/ServerBrowserPage' });
    } else {
      this.authUrl = jStr(res, 'authUrl');
      promptAction.showToast({ message: '服务器浏览器不可用，请用方式②' });
    }
  }

  async googlePhoneAuth(): Promise<void> {
    const res: Record<string, Object> | null = await this.run('auth/start', {});
    if (res) {
      this.authUrl = jStr(res, 'authUrl');
      if (this.authUrl) {
        openLinkOrCopy(this.ctx(), this.authUrl);
      }
    }
  }

  async aliStart(): Promise<void> {
    const res: Record<string, Object> | null = await this.run('auth/start', {});
    if (res) {
      this.qr = jStr(res, 'qrCodeUrl');
      if (this.qr) {
        this.startAliPoll();
      }
    }
  }

  private aliStatusText(): string {
    if (this.pollStatus === 'WaitLogin') {
      return '等待扫码';
    }
    if (this.pollStatus === 'ScanSuccess') {
      return '已扫码，等待确认';
    }
    if (this.pollStatus === 'QRCodeExpired') {
      return '二维码已过期，请重新生成';
    }
    return this.pollStatus ? this.pollStatus : '…';
  }

  /* ── 构建 ── */

  @Builder
  input(text: string, placeholder: string, secret: boolean, which: string) {
    TextInput({ text: text, placeholder: placeholder })
      .type(secret ? InputType.Password : InputType.Normal)
      .margin({ top: Space.S })
      .onChange((v: string) => {
        if (which === 'a') {
          this.fa = v.trim();
        } else if (which === 'b') {
          this.fb = v.trim();
        } else {
          this.fc = v.trim();
        }
      })
  }

  @Builder
  hint(text: string) {
    Text(text).fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary')).width('100%').margin({ top: Space.XS })
  }

  @Builder
  link(text: string, onTap: () => void) {
    Text(text).fontSize(FontSize.ROW).fontColor($r('app.color.accent')).padding({ top: Space.S, bottom: Space.S })
      .onClick(() => {
        onTap();
      })
  }

  @Builder
  dialogBody() {
    if (this.dlgId() === 'github') {
      this.hint('在 GitHub → Settings → Developer settings → Personal access tokens 创建一个 token（建议 Fine-grained，' +
        '只勾需要的仓库与权限：Contents / Issues / Pull requests 读或读写）。')
      this.link('打开 GitHub 创建 token', () => {
        openLinkOrCopy(this.ctx(), 'https://github.com/settings/personal-access-tokens/new');
      })
      this.input(this.fa, 'Personal access token', true, 'a')
    } else if (this.isGoogle() && this.stage === 'client') {
      this.hint('Gmail 和 Google Drive 共用一个你自己的 Google Cloud OAuth 客户端（类型选「桌面应用」）。步骤：建项目 → 启用 ' +
        'Gmail API / Drive API → OAuth 同意屏幕（测试用户加你自己）→ 凭据 → 创建 OAuth 客户端 ID（桌面应用）。')
      this.link('打开 Google Cloud 控制台', () => {
        openLinkOrCopy(this.ctx(), 'https://console.cloud.google.com/apis/credentials');
      })
      this.input(this.fa, 'Client ID', false, 'a')
      this.input(this.fb, 'Client secret', true, 'b')
    } else if (this.isGoogle()) {
      this.hint('① 在服务器浏览器里授权（推荐）：授权页在服务器的 Chromium 打开，授权后自动回到扩展包，无需复制。')
      Button('在服务器浏览器授权')
        .fontSize(FontSize.SECTION)
        .enabled(!this.dlgBusy)
        .backgroundColor($r('app.color.accent'))
        .fontColor($r('app.color.text_on_accent'))
        .margin({ top: Space.S })
        .onClick(() => {
          void this.googleServerAuth();
        })
      this.hint(`② 在手机浏览器授权：授权完成后浏览器会跳到 http://127.0.0.1:${HUB_PORT}/… 并显示「无法访问」，把那一页的完整地址复制回这里。`)
      Button('在手机浏览器打开授权页')
        .fontSize(FontSize.SECTION)
        .enabled(!this.dlgBusy)
        .backgroundColor($r('app.color.accent_surface'))
        .fontColor($r('app.color.accent'))
        .margin({ top: Space.S })
        .onClick(() => {
          void this.googlePhoneAuth();
        })
      if (this.authUrl) {
        this.input(this.fc, '粘贴跳转后的地址', false, 'c')
      }
      this.link('更换 OAuth 客户端', () => {
        this.stage = 'client';
      })
    } else if (this.dlgId() === 'aliyundrive' && this.stage === 'client') {
      this.hint('需要阿里云盘开放平台应用（www.alipan.com/developer 申请，个人开发者可用）。回调地址随意填（扫码授权不用它），权限勾选 ' +
        'user:base、file:all:read、file:all:write（分享还要 file:share:write）。只填 App ID 时用 PKCE 扫码；也可同时填 App Secret。')
      this.input(this.fa, 'App ID (client_id)', false, 'a')
      this.input(this.fb, 'App Secret（可选）', true, 'b')
      this.input(this.fc, '或直接粘贴 refresh token（可选）', true, 'c')
    } else if (this.dlgId() === 'aliyundrive') {
      if (!this.qr) {
        this.hint('生成授权二维码后，用阿里云盘 App 扫码确认（可在另一台设备上打开二维码链接，或在手机上直接打开链接）。')
        Button('生成授权二维码')
          .fontSize(FontSize.SECTION)
          .enabled(!this.dlgBusy)
          .backgroundColor($r('app.color.accent'))
          .fontColor($r('app.color.text_on_accent'))
          .margin({ top: Space.S })
          .onClick(() => {
            void this.aliStart();
          })
      } else {
        this.hint('二维码链接：')
        Text(this.qr).fontSize(FontSize.CAPTION).fontFamily(MONO_FONT).fontColor($r('app.color.text_primary')).width('100%')
        Row({ space: Space.M }) {
          this.link('打开', () => {
            openLinkOrCopy(this.ctx(), this.qr);
          })
          this.link('复制', () => {
            copyText(this.qr, '已复制');
          })
        }
        this.hint('状态：' + this.aliStatusText())
        if (this.pollStatus === 'QRCodeExpired') {
          this.link('重新生成', () => {
            this.qr = '';
            this.pollStatus = '';
          })
        }
      }
      this.link('更换开放平台应用 / 粘贴 refresh token', () => {
        this.stopPoll();
        this.stage = 'client';
      })
    }
    if (this.dlgBusy) {
      LoadingProgress().width(24).height(24).margin({ top: Space.S })
    }
  }

  @Builder
  dialog() {
    Column() {
      Column() {
        Text('连接 ' + jStr(this.dlg, 'name'))
          .fontSize(FontSize.HEADER)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .width('100%')
        Scroll() {
          Column() {
            this.dialogBody()
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
        }
        .constraintSize({ maxHeight: 460 })
        .margin({ top: Space.S })
        Row({ space: Space.S }) {
          Blank()
          Button('取消')
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.field'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => {
              this.closeDialog();
            })
          Button(this.confirmText())
            .fontSize(FontSize.ROW)
            .enabled(this.confirmEnabled())
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .onClick(() => {
              void this.confirm();
            })
        }
        .width('100%')
        .margin({ top: Space.M })
      }
      .padding(Space.L)
      .backgroundColor($r('app.color.surface_raised'))
      .borderRadius(Radius.SHEET)
      .width('90%')
      .onClick(() => {
        // 吞掉点击
      })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
  }

  @Builder
  row(r: Record<string, Object>) {
    Column() {
      Row() {
        Text(this.icon(jStr(r, 'id')))
          .fontSize(20)
          .fontColor($r('app.color.accent'))
          .width(40)
          .height(40)
          .textAlign(TextAlign.Center)
          .borderRadius(12)
          .backgroundColor($r('app.color.accent_surface'))
        Column() {
          Text(jStr(r, 'name')).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_primary'))
          Text(jBool(r, 'connected') ? '已连接 ' + jStr(r, 'account') : (jStr(r, 'error') ? jStr(r, 'error') : '未连接'))
            .fontSize(FontSize.SECTION)
            .fontColor(jStr(r, 'error') ? $r('app.color.danger') : $r('app.color.text_secondary'))
            .maxLines(2)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: Space.M })
        StatusChip({
          text: jBool(r, 'connected') ? '已连接' : (jStr(r, 'error') ? '错误' : '未连接'),
          tone: jBool(r, 'connected') ? 'ok' : (jStr(r, 'error') ? 'bad' : 'neutral')
        })
      }
      .width('100%')
      if (this.busyId === jStr(r, 'id')) {
        Progress({ value: 0, total: 100, type: ProgressType.Linear }).width('100%').margin({ top: Space.S })
      }
      Row({ space: Space.S }) {
        if (!jBool(r, 'connected')) {
          Button('连接')
            .fontSize(FontSize.SECTION)
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .onClick(() => {
              this.openDialog(r);
            })
        } else {
          Button('测试')
            .fontSize(FontSize.SECTION)
            .backgroundColor($r('app.color.accent_surface'))
            .fontColor($r('app.color.accent'))
            .onClick(() => {
              void this.test(jStr(r, 'id'));
            })
          Button('断开')
            .fontSize(FontSize.SECTION)
            .backgroundColor($r('app.color.field'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => {
              void this.action(jStr(r, 'id'), 'disconnect', '已断开', {});
            })
        }
        if (this.isAdded(r)) {
          StatusChip({ text: '已在 DSH', tone: 'ok' })
        } else if (jBool(r, 'connected')) {
          Text('加到 DSH').fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).onClick(() => {
            void this.addToDsh(r);
          })
        }
      }
      .width('100%')
      .margin({ top: Space.S })
    }
    .padding(Space.M)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XS, bottom: Space.XS })
  }

  build() {
    Stack() {
      Column() {
        PageHeader({
          title: '连接器', subtitle: '在服务器上运行 · 给 DSH agent 用的 MCP', actionText: '刷新',
          onBack: () => {
            router.back();
          },
          onAction: () => {
            if (this.phase === 'ready') {
              void this.reload();
            } else {
              void this.connect();
            }
          }
        })
        if (this.phase !== 'ready') {
          Column() {
            CompanionGate({
              phase: this.phase, error: this.gateError, feature: '连接器', modules: ['connectors'],
              onRetry: () => {
                void this.connect();
              }
            })
          }
          .layoutWeight(1)
        } else {
          Scroll() {
            Column() {
              InfoBanner({
                text: 'token / refresh token 只存在服务器的扩展包凭据库里（加密、仅本机），不在手机上、也不会出现在 agent 的对话里。' +
                  '连上后点「加到 DSH」，新会话里 agent 就有 mcp__<名称>__* 工具。',
                tone: 'info'
              })
              ForEach(this.rows, (r: Record<string, Object>) => {
                this.row(r)
              }, (r: Record<string, Object>) => jStr(r, 'id') + jBool(r, 'connected') + jStr(r, 'error') + this.isAdded(r) +
                (this.busyId === jStr(r, 'id')))
              SectionTitle({ text: '百度网盘' })
              InfoBanner({
                text: '本版不做。可行性：百度网盘开放平台支持个人开发者，OAuth 授权码 / 设备码流程，文件列表、搜索、分片上传、下载都有官方接口；' +
                  '分享链接接口不对普通应用开放。计划按阿里云盘同样方式接入。',
                tone: 'info'
              })
            }
            .width('100%')
            .padding({ bottom: Space.XXL })
          }
          .layoutWeight(1)
          .align(Alignment.Top)
          .scrollBar(BarState.Off)
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.bg_subtle'))

      if (this.dlg) {
        this.dialog()
      }
    }
    .width('100%')
    .height('100%')
  }
}

