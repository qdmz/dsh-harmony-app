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
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay } from '../components/NavDrawer';

@Entry
@Component
struct ConnectorsPage {
  @State showDrawer: boolean = false;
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
      promptAction.showToast({ message: T('test_passed') + jStr(r, 'account') });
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
      promptAction.showToast({ message: err ? err : T('added_to_dsh_available_in_new') });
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
        promptAction.showToast({ message: T('aliyun_drive_connected') });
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
        promptAction.showToast({ message: T('connected_2') + jStr(jObj(res, 'connector'), 'account') });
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
        promptAction.showToast({ message: T('authorized') + jStr(res, 'account') });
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
          promptAction.showToast({ message: T('aliyun_drive_connected') });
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
      return T('connect');
    }
    if (this.stage === 'client') {
      return T('next');
    }
    if (this.isGoogle() && this.authUrl) {
      return T('finish_authorization');
    }
    return T('close');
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
      promptAction.showToast({ message: T('auth_page_opened_in_the_server') });
      this.dlg = null;
      router.pushUrl({ url: 'pages/ServerBrowserPage' });
    } else {
      this.authUrl = jStr(res, 'authUrl');
      promptAction.showToast({ message: T('server_browser_unavailable_use') });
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
      return T('waiting_for_scan');
    }
    if (this.pollStatus === 'ScanSuccess') {
      return T('scanned_waiting_for_confirmation');
    }
    if (this.pollStatus === 'QRCodeExpired') {
      return T('qr_code_expired_generate_a_new_one');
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
      this.hint(T('create_a_token_at_github_settings') +
        T('tick_only_the_repos_and_permissions'))
      this.link(T('open_github_to_create_a_token'), () => {
        openLinkOrCopy(this.ctx(), 'https://github.com/settings/personal-access-tokens/new');
      })
      this.input(this.fa, 'Personal access token', true, 'a')
    } else if (this.isGoogle() && this.stage === 'client') {
      this.hint(T('gmail_and_google_drive_share_one') +
        T('gmail_api_drive_api_oauth_consent'))
      this.link(T('open_google_cloud_console'), () => {
        openLinkOrCopy(this.ctx(), 'https://console.cloud.google.com/apis/credentials');
      })
      this.input(this.fa, 'Client ID', false, 'a')
      this.input(this.fb, 'Client secret', true, 'b')
    } else if (this.isGoogle()) {
      this.hint(T('authorize_in_the_server_browser_2'))
      Button(T('authorize_in_the_server_browser'))
        .fontSize(FontSize.SECTION)
        .enabled(!this.dlgBusy)
        .backgroundColor($r('app.color.accent'))
        .fontColor($r('app.color.text_on_accent'))
        .margin({ top: Space.S })
        .onClick(() => {
          void this.googleServerAuth();
        })
      this.hint(TF('authorize_in_the_phone_browser', HUB_PORT))
      Button(T('open_the_auth_page_in_the_phone'))
        .fontSize(FontSize.SECTION)
        .enabled(!this.dlgBusy)
        .backgroundColor($r('app.color.accent_surface'))
        .fontColor($r('app.color.accent'))
        .margin({ top: Space.S })
        .onClick(() => {
          void this.googlePhoneAuth();
        })
      if (this.authUrl) {
        this.input(this.fc, T('paste_the_redirected_address'), false, 'c')
      }
      this.link(T('change_oauth_client'), () => {
        this.stage = 'client';
      })
    } else if (this.dlgId() === 'aliyundrive' && this.stage === 'client') {
      this.hint(T('needs_an_aliyun_drive_open_platform') +
        T('user_base_file_all_read_file_all'))
      this.input(this.fa, 'App ID (client_id)', false, 'a')
      this.input(this.fb, T('app_secret_optional'), true, 'b')
      this.input(this.fc, T('or_paste_a_refresh_token_directly'), true, 'c')
    } else if (this.dlgId() === 'aliyundrive') {
      if (!this.qr) {
        this.hint(T('after_generating_the_authorization'))
        Button(T('generate_authorization_qr_code'))
          .fontSize(FontSize.SECTION)
          .enabled(!this.dlgBusy)
          .backgroundColor($r('app.color.accent'))
          .fontColor($r('app.color.text_on_accent'))
          .margin({ top: Space.S })
          .onClick(() => {
            void this.aliStart();
          })
      } else {
        this.hint(T('qr_link'))
        Text(this.qr).fontSize(FontSize.CAPTION).fontFamily(MONO_FONT).fontColor($r('app.color.text_primary')).width('100%')
        Row({ space: Space.M }) {
          this.link(T('open'), () => {
            openLinkOrCopy(this.ctx(), this.qr);
          })
          this.link(T('copy'), () => {
            copyText(this.qr, T('copied'));
          })
        }
        this.hint(T('status_2') + this.aliStatusText())
        if (this.pollStatus === 'QRCodeExpired') {
          this.link(T('regenerate'), () => {
            this.qr = '';
            this.pollStatus = '';
          })
        }
      }
      this.link(T('change_open_platform_app_paste'), () => {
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
        Text(T('connection') + jStr(this.dlg, 'name'))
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
          Button(T('cancel'))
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
          Text(jBool(r, 'connected') ? T('connected_2') + jStr(r, 'account') : (jStr(r, 'error') ? jStr(r, 'error') : T('not_connected')))
            .fontSize(FontSize.SECTION)
            .fontColor(jStr(r, 'error') ? $r('app.color.danger') : $r('app.color.text_secondary'))
            .maxLines(2)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: Space.M })
        StatusChip({
          text: jBool(r, 'connected') ? T('connected') : (jStr(r, 'error') ? T('error') : T('not_connected')),
          tone: jBool(r, 'connected') ? 'ok' : (jStr(r, 'error') ? 'bad' : 'neutral')
        })
      }
      .width('100%')
      if (this.busyId === jStr(r, 'id')) {
        Progress({ value: 0, total: 100, type: ProgressType.Linear }).width('100%').margin({ top: Space.S })
      }
      Row({ space: Space.S }) {
        if (!jBool(r, 'connected')) {
          Button(T('connect'))
            .fontSize(FontSize.SECTION)
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .onClick(() => {
              this.openDialog(r);
            })
        } else {
          Button(T('test'))
            .fontSize(FontSize.SECTION)
            .backgroundColor($r('app.color.accent_surface'))
            .fontColor($r('app.color.accent'))
            .onClick(() => {
              void this.test(jStr(r, 'id'));
            })
          Button(T('disconnect'))
            .fontSize(FontSize.SECTION)
            .backgroundColor($r('app.color.field'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => {
              void this.action(jStr(r, 'id'), 'disconnect', T('disconnected'), {});
            })
        }
        if (this.isAdded(r)) {
          StatusChip({ text: T('already_in_dsh'), tone: 'ok' })
        } else if (jBool(r, 'connected')) {
          Text(T('add_to_dsh')).fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).onClick(() => {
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
    .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
    .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XS, bottom: Space.XS })
  }

  build() {
    Stack() {
      Column() {
        PageHeader({
        showMenu: true, onMenu: () => { this.showDrawer = true; },
          title: T('connectors'), subtitle: T('runs_on_the_server_mcp_for_the_dsh'), actionText: T('refresh'),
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
              phase: this.phase, error: this.gateError, feature: T('connectors'), modules: ['connectors'],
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
                text: T('the_token_refresh_token_live_only_in') +
                  T('once_connected_tap_add_to_dsh_and'),
                tone: 'info'
              })
              ForEach(this.rows, (r: Record<string, Object>) => {
                this.row(r)
              }, (r: Record<string, Object>) => jStr(r, 'id') + jBool(r, 'connected') + jStr(r, 'error') + this.isAdded(r) +
                (this.busyId === jStr(r, 'id')))
              SectionTitle({ text: T('baidu_netdisk') })
              InfoBanner({
                text: T('not_in_this_version_feasibility_the') +
                  T('the_share_link_api_isn_t_open_to'),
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

      NavDrawerOverlay({ current: 'pages/ConnectorsPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
  }
}

