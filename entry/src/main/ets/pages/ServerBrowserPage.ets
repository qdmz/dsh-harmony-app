/**
 * 服务器浏览器（1.0.6，对齐安卓 1.0.6）：DSH 宿主所在 Linux 服务器上常驻的有界面 Chromium
 * （Xvfb + x11vnc + noVNC 查看页 + Playwright MCP，全部只绑 127.0.0.1）。
 * App 经加密预览管道读 6080 /api/status、在 ArkWeb 里打开查看页（本机回环代理 → 管道 → 宿主 6080，noVNC 的 WebSocket 同源走同一条路），
 * 一键把 Playwright MCP 写进宿主 mcp-manager 设置（servers.browser，即时生效），agent 与你操作同一个浏览器、同一套 cookie。
 * 没装时显示安装命令（独立脚本或扩展包 --browser），不报错。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { webview } from '@kit.ArkWeb';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import {
  BROWSER_DOCS, BROWSER_SYSTEMD_START, BROWSER_WEB_PORT, BrowserStatus, WAKE_BACKOFF_MS, WAKE_RETRY_CODES, WakeBox,
  addMcpToDsh, browserInstallCommand, browserMcpUrl, SILENT_ABSENT_CODE, SILENT_NOANSWER_CODE, companionInstallCommand,
  fetchBrowserStatus, mcpAdded, silentErrorText, startWake, wakeBudgetSeconds,
  wakeConfirmsBrowserNotInstalled, wakeRetry, wakeSummary
} from '../common/Companion';
import { ApiError } from '../common/Models';
import { LocalPipeProxy, diagnoseSilentClose, handshakeHint, isPipeFault } from '../common/PreviewPipe';
import { FontSize, MONO_FONT, Radius, Space } from '../common/Design';
import { copyText, openLinkOrCopy } from '../common/Util';
import { CmdBox, EmptyState, InfoBanner, PageHeader, SectionTitle, StatusChip } from '../components/Ui';
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay } from '../components/NavDrawer';
import { NeutralCard, gateErrorCode } from '../components/CompanionGate';

interface BrowserProbe {
  st: BrowserStatus | null;
  err: ApiError | null;
}

function probeReachable(p: BrowserProbe): boolean {
  return p.st !== null && p.st.reachable;
}

/** 值得唤醒重试：端口没服务、零字节 / 半截关闭（1.1.2）。 */
function browserRetryable(p: BrowserProbe): boolean {
  if (p.st !== null) {
    return !p.st.reachable && p.st.portDown;
  }
  return p.err !== null && WAKE_RETRY_CODES.indexOf(p.err.code) >= 0;
}

/** 等后台唤醒结束（最多 12 秒），「不等了」立即返回。 */
async function waitWakeOrSkip(box: WakeBox, skipped: () => boolean): Promise<void> {
  let waited: number = 0;
  while (!box.done && waited < 12000 && !skipped()) {
    await new Promise<void>((resolve: () => void) => {
      setTimeout(() => {
        resolve();
      }, 250);
    });
    waited += 250;
  }
}

@Entry
@Component
struct ServerBrowserPage {
  @State showDrawer: boolean = false;
  @State moreInstall: boolean = false;
  @State showInstall: boolean = false;
  @State stage: string = 'connecting'; // connecting | pipe-failed | not-installed | degraded | ready
  @State step: string = '';
  @State err: string = '';
  @State status: BrowserStatus | null = null;
  @State viewing: boolean = false;
  @State mcpOk: boolean = false;
  @State panel: string = ''; // status | install | usage
  @State loadError: string = '';
  @State viewUrl: string = '';
  /** 唤醒 + 退避重试中（1.1.2）：显示「不等了」。 */
  @State waking: boolean = false;
  @State skipWait: boolean = false;
  @State retries: number = 0;
  private wakeDiag: string = '';
  private api: ApiClient | null = null;
  private proxy: LocalPipeProxy | null = null;
  private controller: webview.WebviewController = new webview.WebviewController();

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    this.api = await openClient(this.ctx());
    if (!this.api) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    await this.connect();
  }

  aboutToDisappear(): void {
    const p: LocalPipeProxy | null = this.proxy;
    this.proxy = null;
    if (p) {
      void p.stop();
    }
  }

  /**
   * 连接：读 6080 /api/status。没回应（端口没服务 / 零字节或半截关闭）时先唤醒（扩展包唤醒器会顺带拉起服务器浏览器）
   * 并按 WAKE_BACKOFF_MS 退避重试约 13 秒（1.1.2，对齐安卓 1.1.8）；force =「尝试拉起」，不论原因都唤醒。
   * 「未安装」只在唤醒器确认没有 /etc/dsh-browser 时才说，其它一律「可能未安装或未运行」。
   */
  async connect(force: boolean = false): Promise<void> {
    if (!this.api) {
      return;
    }
    const api: ApiClient = this.api;
    this.stage = 'connecting';
    this.err = '';
    this.retries = 0;
    this.wakeDiag = '';
    this.step = TF('setting_up_the_encrypted_preview', BROWSER_WEB_PORT);
    try {
      this.step = T('reading_server_browser_status');
      let probe: BrowserProbe = await this.probe(api);
      let box: WakeBox | null = null;
      if (!probeReachable(probe) && (force || browserRetryable(probe))) {
        this.waking = true;
        this.skipWait = false;
        this.step = T('cw_waking_browser');
        box = startWake(api);
        let last: BrowserProbe = probe;
        try {
          const ok: BrowserProbe | null = await wakeRetry<BrowserProbe>(async (i: number): Promise<BrowserProbe | null> => {
            if (i === 0) {
              return null;
            }
            const q: BrowserProbe = await this.probe(api);
            if (probeReachable(q)) {
              return q;
            }
            last = q;
            return null;
          }, () => this.skipWait, (n: number, ms: number) => {
            this.retries = n;
            this.step = TF('cw_retrying_browser', n, wakeBudgetSeconds());
          }, WAKE_BACKOFF_MS);
          if (ok !== null) {
            probe = ok;
          } else {
            if (!this.skipWait) {
              this.step = T('cw_waiting_waker');
              await waitWakeOrSkip(box, () => this.skipWait);
            }
            if (box.result !== null && box.result.available && !this.skipWait) {
              this.step = T('cw_wake_done_checking');
              const q: BrowserProbe = await this.probe(api);
              probe = probeReachable(q) ? q : last;
            } else {
              probe = last;
            }
          }
        } finally {
          this.waking = false;
        }
        this.wakeDiag = `retries=${this.retries} ` + wakeSummary(box.result);
      }
      if (probe.err !== null) {
        throw probe.err;
      }
      const st: BrowserStatus = probe.st as BrowserStatus;
      this.status = st;
      await this.refreshMcp();
      if (!st.reachable) {
        this.err = st.error;
        // 端口没服务：唤醒器确认没装才说「未安装」，否则「可能未安装或未运行」
        if (st.portDown && !wakeConfirmsBrowserNotInstalled(box !== null ? box.result : null)) {
          this.err = `${SILENT_ABSENT_CODE}: ${st.error}`;
          this.stage = 'pipe-failed';
          return;
        }
        this.stage = 'not-installed';
        return;
      }
      this.stage = st.ok ? 'ready' : 'degraded';
      if (st.ok) {
        await this.openView();
      }
    } catch (e) {
      this.waking = false;
      this.err = e instanceof ApiError ? `${(e as ApiError).code}: ${(e as Error).message}` : (e as Error).message;
      if (e instanceof ApiError && (e as ApiError).code === 'preview-empty') {
        // 零字节关闭：先对照判断是不是「没装 / 没运行」（1.1.1）
        this.step = T('sb_checking_installed');
        this.err = silentErrorText(await diagnoseSilentClose(api), this.err);
      }
      this.stage = 'pipe-failed';
    }
  }

  private async probe(api: ApiClient): Promise<BrowserProbe> {
    try {
      const p: BrowserProbe = { st: await fetchBrowserStatus(api), err: null };
      return p;
    } catch (e) {
      if (e instanceof ApiError) {
        const p: BrowserProbe = { st: null, err: e as ApiError };
        return p;
      }
      throw e as Error;
    }
  }

  private diagText(): string {
    return `server-browser ${BROWSER_WEB_PORT} · ${this.stage}: ${this.err}` + (this.wakeDiag ? '\n' + this.wakeDiag : '');
  }

  /** 「尝试拉起」+「复制诊断」。 */
  @Builder
  wakeRow() {
    Row({ space: Space.S }) {
      Button(T('cw_try_start'))
        .fontSize(FontSize.ROW)
        .backgroundColor($r('app.color.accent'))
        .fontColor($r('app.color.text_on_accent'))
        .onClick(() => {
          void this.connect(true);
        })
      Button(T('copy_diagnostics'))
        .fontSize(FontSize.ROW)
        .backgroundColor($r('app.color.accent_surface'))
        .fontColor($r('app.color.accent'))
        .onClick(() => {
          copyText(this.diagText(), T('diagnostics_copied'));
        })
    }
    .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
    .width('100%')
  }

  async refreshMcp(): Promise<void> {
    if (!this.api) {
      return;
    }
    try {
      this.mcpOk = mcpAdded(await this.api.getHostSettings(), 'browser', browserMcpUrl());
    } catch (e) {
      this.mcpOk = false;
    }
  }

  async openView(): Promise<void> {
    if (!this.api) {
      return;
    }
    try {
      if (!this.proxy) {
        const p: LocalPipeProxy = new LocalPipeProxy(this.api, BROWSER_WEB_PORT);
        await p.start();
        this.proxy = p;
      }
      this.viewUrl = this.proxy.url('/');
      this.viewing = true;
      this.stage = 'ready';
    } catch (e) {
      this.loadError = (e as Error).message;
    }
  }

  async refreshStatus(): Promise<void> {
    if (!this.api) {
      return;
    }
    try {
      this.status = await fetchBrowserStatus(this.api);
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
    }
    await this.refreshMcp();
  }

  async addMcp(): Promise<void> {
    if (!this.api) {
      return;
    }
    try {
      const err: string | null = await addMcpToDsh(this.api, 'browser', browserMcpUrl(), 'sudo dsh-browser register-dsh');
      promptAction.showToast({ message: err ? err : T('playwright_mcp_browser_added_to_dsh') });
      await this.refreshMcp();
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
    }
  }

  private chip(): string {
    if (this.stage === 'connecting') {
      return T('connecting_2');
    }
    if (this.stage === 'not-installed') {
      return T('not_installed');
    }
    if (this.stage === 'degraded') {
      return T('some_services_not_running');
    }
    if (this.stage === 'pipe-failed' && gateErrorCode(this.err) === SILENT_ABSENT_CODE) {
      return T('cw_chip_maybe_not_running');
    }
    if (this.stage === 'pipe-failed') {
      return T('channel_not_established');
    }
    return T('chromium_on_the_host');
  }

  private statusLines(): string[] {
    const s: BrowserStatus | null = this.status;
    if (!s || !s.reachable) {
      return [T('no_status_read_yet')];
    }
    const lines: string[] = [
      TF('version_resolution', s.version || '?', s.resolution || '?'),
      TF('view_vnc_127_0_0_1_5900', s.vnc ? T('running') : T('not_running'), s.vncPassword ? T('vnc_password_set') : ''),
      TF('chromium_cdp_9222_tabs', s.cdp ? T('running') : T('not_running'), s.browser ? ' · ' + s.browser : '', s.tabs),
      `Playwright MCP（${s.mcpUrl || browserMcpUrl()}）：${s.mcp ? T('running') : T('not_running')}`,
      TF('local_http_proxy', s.proxyPort > 0 ? (s.proxy ? T('running_127_0_0_1') + s.proxyPort : T('not_running')) : T('not_installed_add_with_proxy_when')),
      s.activeUrl ? TF('current_page', s.activeTitle ? s.activeTitle + ' · ' : '', s.activeUrl) : ''
    ];
    return lines.filter((x: string) => !!x);
  }

  private prompts(): string[] {
    return [
      T('use_the_server_browser_browser_tool'),
      T('use_the_browser_tool_to_sign_up_at'),
      T('i_ve_signed_in_to_the_xxx_site_in')
    ];
  }

  /** 折叠开关；which = 'more'（更多安装方式）| 'install'（还没安装？）。直接读 @State，保证刷新。 */
  @Builder
  moreToggle(which: string) {
    Row() {
      Text(which === 'more' ? (this.moreInstall ? T('cg_less_install_options') : T('cg_more_install_options')) :
        T('not_installed_yet')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
      Blank()
      Text((which === 'more' ? this.moreInstall : this.showInstall) ? '▴' : '▾')
        .fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
    }
    .width('100%')
    .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE + Space.XS, top: Space.S, bottom: Space.S })
    .onClick(() => {
      if (which === 'more') {
        this.moreInstall = !this.moreInstall;
      } else {
        this.showInstall = !this.showInstall;
      }
    })
  }

  /** 安装说明：full=false 时只给主命令，其余折叠（1.1.0）。 */
  @Builder
  installGuide(full: boolean) {
    SectionTitle({ text: T('run_on_the_host_server_root') })
    CmdBox({ cmd: browserInstallCommand(false, false) })
    if (!full) {
      this.moreToggle('more')
    }
    if (full || this.moreInstall) {
      this.installRest()
    }
  }

  @Builder
  installRest() {
    Text(T('if_jsdelivr_is_unreachable_from')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
      .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
    CmdBox({ cmd: browserInstallCommand(true, false) })
    Text(T('also_install_the_local_proxy_for')).fontSize(FontSize.CAPTION)
      .fontColor($r('app.color.text_tertiary')).padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
    CmdBox({ cmd: browserInstallCommand(false, true) })
    Text(T('or_install_together_with_the_unified')).fontSize(FontSize.CAPTION)
      .fontColor($r('app.color.text_tertiary')).padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
    CmdBox({ cmd: companionInstallCommand(['all'], false, true) })
    Text(T('the_script_detects_apt_dnf_yum') +
      T('chromium_x11vnc_viewer_page'))
      .fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
      .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.XS }).width('100%')
    SectionTitle({ text: T('common_admin_commands') })
    CmdBox({ cmd: 'sudo dsh-browser status' })
    CmdBox({ cmd: 'sudo dsh-browser restart' })
    CmdBox({ cmd: 'sudo dsh-browser logs chromium' })
    Text(T('full_guide_github')).fontSize(FontSize.ROW).fontColor($r('app.color.accent'))
      .padding({ left: Space.PAGE + Space.XS, top: Space.S, bottom: Space.S }).width('100%')
      .onClick(() => {
        openLinkOrCopy(this.ctx(), BROWSER_DOCS);
      })
  }

  @Builder
  usage() {
    if (this.mcpOk) {
      InfoBanner({
        text: T('playwright_mcp_has_been_added_to_dsh'),
        tone: 'ok'
      })
    } else {
      InfoBanner({
        text: T('first_add_playwright_mcp_to_dsh_tap'),
        tone: 'warn', actionText: T('add_to_dsh'), onAction: () => {
          void this.addMcp();
        }
      })
    }
    SectionTitle({ text: T('example_prompts_tap_to_copy') })
    ForEach(this.prompts(), (p: string) => {
      Text(p)
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_primary'))
        .padding(Space.M)
        .backgroundColor($r('app.color.surface_raised'))
        .borderRadius(Radius.ROW)
        .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XS, bottom: Space.XS })
        .onClick(() => {
          copyText(p, T('copied'));
        })
    }, (p: string) => p)
    Text(T('the_agent_uses_the_same_browser_and'))
      .fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
      .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.XS, bottom: Space.L }).width('100%')
  }

  @Builder
  sheet() {
    Column() {
      Column() {
        Text(this.panel === 'status' ? T('server_browser_status') : (this.panel === 'install' ? T('server_side_install_and_management') : T('let_the_dsh_agent_use_the_server')))
          .fontSize(FontSize.HEADER).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_primary')).width('100%')
        Scroll() {
          Column() {
            if (this.panel === 'status') {
              ForEach(this.statusLines(), (l: string) => {
                Text(l).fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary')).width('100%')
                  .margin({ top: Space.XS })
              }, (l: string) => l)
            } else if (this.panel === 'install') {
              this.installGuide(true)
            } else {
              this.usage()
            }
          }
          .width('100%')
        }
        .constraintSize({ maxHeight: 520 })
        .margin({ top: Space.S })
        Row() {
          Blank()
          Button(T('close'))
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.field'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => {
              this.panel = '';
            })
        }
        .width('100%')
        .margin({ top: Space.M })
      }
      .padding(Space.L)
      .backgroundColor($r('app.color.surface_raised'))
      .borderRadius(Radius.SHEET)
      .width('94%')
      .onClick(() => {
        // 吞掉点击
      })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
    .onClick(() => {
      this.panel = '';
    })
  }

  @Builder
  toolbarBar() {
    Scroll() {
      Row({ space: Space.S }) {
        StatusChip({ text: this.chip(), tone: this.stage === 'ready' ? 'ok' : (this.stage === 'connecting' ? 'neutral' : 'bad') })
        Text(T('status')).fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).onClick(() => {
          void this.refreshStatus();
          this.panel = 'status';
        })
        if (this.mcpOk) {
          StatusChip({ text: T('connected_to_dsh'), tone: 'ok' })
        } else {
          Text(T('add_to_dsh')).fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).onClick(() => {
            void this.addMcp();
          })
        }
        Text(T('how_the_agent_uses_it')).fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).onClick(() => {
          this.panel = 'usage';
        })
        Text(T('install_manage')).fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).onClick(() => {
          this.panel = 'install';
        })
        Text(T('copy_diagnostics')).fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).onClick(() => {
          copyText(`server-browser ${BROWSER_WEB_PORT}: stage=${this.stage} ${this.err} ${this.loadError}`, T('diagnostics_copied_2'));
        })
      }
      .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.XS, bottom: Space.XS })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
  }

  build() {
    Stack() {
      Column() {
        PageHeader({
        showMenu: true, onMenu: () => { this.showDrawer = true; },
          title: T('server_browser'), subtitle: this.status && this.status.activeUrl ? this.status.activeUrl : T('view_and_control_over_the_dsh'),
          actionText: T('refresh'),
          onBack: () => {
            router.back();
          },
          onAction: () => {
            if (this.viewing) {
              this.controller.refresh();
              void this.refreshStatus();
            } else {
              void this.connect();
            }
          }
        })
        this.toolbarBar()
        if (this.stage === 'connecting') {
          Column() {
            LoadingProgress().width(36).height(36)
            Text(this.step).fontSize(FontSize.SECTION).fontColor($r('app.color.text_tertiary')).margin({ top: Space.S })
              .textAlign(TextAlign.Center).padding({ left: Space.PAGE, right: Space.PAGE })
            if (this.waking) {
              Button(T('cw_stop_waiting'))
                .fontSize(FontSize.ROW)
                .enabled(!this.skipWait)
                .backgroundColor($r('app.color.accent_surface'))
                .fontColor($r('app.color.accent'))
                .margin({ top: Space.M })
                .onClick(() => {
                  this.skipWait = true;
                })
            }
          }
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.viewing) {
          if (this.loadError) {
            InfoBanner({ text: T('viewer_page_failed_to_load') + this.loadError, tone: 'error', actionText: T('retry'), onAction: () => {
              this.loadError = '';
              this.controller.refresh();
            } })
          }
          Web({ src: this.viewUrl, controller: this.controller })
            .javaScriptAccess(true)
            .domStorageAccess(true)
            .layoutWeight(1)
            .width('100%')
            .onErrorReceive((event: OnErrorReceiveEvent) => {
              if (event.request.isMainFrame()) {
                this.loadError = event.error.getErrorInfo();
              }
            })
        } else {
          Scroll() {
            Column() {
              if (this.stage === 'pipe-failed' && gateErrorCode(this.err) === SILENT_ABSENT_CODE) {
                EmptyState({
                  glyph: '◉', title: T('sb_silent_title'),
                  text: (this.retries > 0 ? TF('cw_waited_prefix', this.retries) : '') + TF('cw_sb_silent_text', BROWSER_WEB_PORT)
                })
                this.wakeRow()
                Text(T('cw_sb_start_hint')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
                  .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.L }).width('100%')
                CmdBox({ cmd: BROWSER_SYSTEMD_START })
                CmdBox({ cmd: 'sudo dsh-browser status' })
                SectionTitle({ text: T('cw_not_installed_yet') })
                CmdBox({ cmd: companionInstallCommand(['browser'], false, true) })
                Button(T('installed_check_again'))
                  .fontSize(FontSize.ROW)
                  .backgroundColor($r('app.color.accent_surface'))
                  .fontColor($r('app.color.accent'))
                  .margin({ top: Space.M })
                  .onClick(() => {
                    void this.connect();
                  })
                Text(T('cg_silent_relay')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
                  .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.S }).width('100%')
                this.moreToggle('more')
                if (this.moreInstall) {
                  this.installRest()
                }
              } else if (this.stage === 'pipe-failed' && gateErrorCode(this.err) === SILENT_NOANSWER_CODE) {
                NeutralCard({ glyph: '!', title: T('sb_noanswer_title'), text: TF('cg_noanswer_text', BROWSER_WEB_PORT) })
                CmdBox({ cmd: 'systemctl status dsh-browser.target' })
                CmdBox({ cmd: 'sudo dsh-browser restart' })
                this.wakeRow()
                Button(T('retry'))
                  .fontSize(FontSize.ROW)
                  .backgroundColor($r('app.color.accent'))
                  .fontColor($r('app.color.text_on_accent'))
                  .margin({ top: Space.M })
                  .onClick(() => {
                    void this.connect();
                  })
              } else if (this.stage === 'pipe-failed') {
                if (isPipeFault(gateErrorCode(this.err))) {
                  NeutralCard({ glyph: '⇄', title: T('cg_pipe_down_title'), text: T('sb_pipe_down_text') })
                  InfoBanner({ text: this.err, tone: 'warn', actionText: T('retry'), onAction: () => {
                    void this.connect();
                  } })
                  if (handshakeHint(0, gateErrorCode(this.err))) {
                    Text(handshakeHint(0, gateErrorCode(this.err)))
                      .fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
                      .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
                  }
                } else {
                  InfoBanner({ text: T('couldn_t_reach_the_host_through_the') + this.err, tone: 'error', actionText: T('retry'), onAction: () => {
                    void this.connect();
                  } })
                }
                this.moreToggle('install')
                if (this.showInstall) {
                  this.installGuide(false)
                }
              } else if (this.stage === 'not-installed') {
                EmptyState({
                  glyph: '◉', title: T('server_browser_not_installed'),
                  text: TF('the_server_browser_isn_t_running_on', BROWSER_WEB_PORT)
                })
                this.installGuide(false)
                Button(T('installed_check_again'))
                  .fontSize(FontSize.ROW)
                  .backgroundColor($r('app.color.accent'))
                  .fontColor($r('app.color.text_on_accent'))
                  .margin({ top: Space.M, bottom: Space.XXL })
                  .onClick(() => {
                    void this.connect();
                  })
              } else if (this.stage === 'degraded') {
                InfoBanner({ text: T('the_server_browser_is_installed_but'), tone: 'warn' })
                ForEach(this.statusLines(), (l: string) => {
                  Text(l).fontSize(FontSize.SECTION).fontFamily(MONO_FONT).fontColor($r('app.color.text_secondary'))
                    .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: 2 }).width('100%')
                }, (l: string) => l)
                Text(T('on_the_server_run_sudo_dsh_browser'))
                  .fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
                  .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.S }).width('100%')
                Row({ space: Space.S }) {
                  Button(T('check_again'))
                    .fontSize(FontSize.ROW)
                    .backgroundColor($r('app.color.accent'))
                    .fontColor($r('app.color.text_on_accent'))
                    .onClick(() => {
                      void this.connect();
                    })
                  Button(T('open_the_view_anyway'))
                    .fontSize(FontSize.ROW)
                    .backgroundColor($r('app.color.accent_surface'))
                    .fontColor($r('app.color.accent'))
                    .onClick(() => {
                      void this.openView();
                    })
                }
                .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
                .width('100%')
              }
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

      if (this.panel) {
        this.sheet()
      }

      NavDrawerOverlay({ current: 'pages/ServerBrowserPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
  }
}
