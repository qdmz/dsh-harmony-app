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
  BROWSER_DOCS, BROWSER_WEB_PORT, BrowserStatus, addMcpToDsh, browserInstallCommand, browserMcpUrl,
  companionInstallCommand, fetchBrowserStatus, mcpAdded
} from '../common/Companion';
import { ApiError } from '../common/Models';
import { LocalPipeProxy } from '../common/PreviewPipe';
import { FontSize, MONO_FONT, Radius, Space } from '../common/Design';
import { copyText, openLinkOrCopy } from '../common/Util';
import { CmdBox, EmptyState, InfoBanner, PageHeader, SectionTitle, StatusChip } from '../components/Ui';

@Entry
@Component
struct ServerBrowserPage {
  @State stage: string = 'connecting'; // connecting | pipe-failed | not-installed | degraded | ready
  @State step: string = '';
  @State err: string = '';
  @State status: BrowserStatus | null = null;
  @State viewing: boolean = false;
  @State mcpOk: boolean = false;
  @State panel: string = ''; // status | install | usage
  @State loadError: string = '';
  @State viewUrl: string = '';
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

  async connect(): Promise<void> {
    if (!this.api) {
      return;
    }
    this.stage = 'connecting';
    this.err = '';
    this.step = `正在建立加密预览通道 → 宿主 localhost:${BROWSER_WEB_PORT}…`;
    try {
      this.step = '正在读取服务器浏览器状态…';
      const st: BrowserStatus = await fetchBrowserStatus(this.api);
      this.status = st;
      await this.refreshMcp();
      if (!st.reachable) {
        this.err = st.error;
        this.stage = 'not-installed';
        return;
      }
      this.stage = st.ok ? 'ready' : 'degraded';
      if (st.ok) {
        await this.openView();
      }
    } catch (e) {
      this.err = e instanceof ApiError ? `${(e as ApiError).code}: ${(e as Error).message}` : (e as Error).message;
      this.stage = 'pipe-failed';
    }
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
      promptAction.showToast({ message: err ? err : '已把 Playwright MCP（browser）加到 DSH，新会话里即可使用' });
      await this.refreshMcp();
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
    }
  }

  private chip(): string {
    if (this.stage === 'connecting') {
      return '连接中…';
    }
    if (this.stage === 'not-installed') {
      return '未安装';
    }
    if (this.stage === 'degraded') {
      return '部分服务未运行';
    }
    if (this.stage === 'pipe-failed') {
      return '通道未建立';
    }
    return '宿主上的 Chromium';
  }

  private statusLines(): string[] {
    const s: BrowserStatus | null = this.status;
    if (!s || !s.reachable) {
      return ['还没有读到状态'];
    }
    const lines: string[] = [
      `版本 ${s.version || '?'} · 分辨率 ${s.resolution || '?'}`,
      `画面（VNC 127.0.0.1:5900）：${s.vnc ? '运行中' : '未运行'}${s.vncPassword ? ' · 已设 VNC 密码' : ''}`,
      `Chromium（CDP 9222）：${s.cdp ? '运行中' : '未运行'}${s.browser ? ' · ' + s.browser : ''} · ${s.tabs} 个标签页`,
      `Playwright MCP（${s.mcpUrl || browserMcpUrl()}）：${s.mcp ? '运行中' : '未运行'}`,
      `本机 HTTP 代理：${s.proxyPort > 0 ? (s.proxy ? '运行中 127.0.0.1:' + s.proxyPort : '未运行') : '未安装（安装时加 --with-proxy）'}`,
      s.activeUrl ? `当前页：${s.activeTitle ? s.activeTitle + ' · ' : ''}${s.activeUrl}` : ''
    ];
    return lines.filter((x: string) => !!x);
  }

  private prompts(): string[] {
    return [
      '用服务器浏览器（browser 工具）打开 https://news.ycombinator.com ，把前 10 条标题和链接整理成表格。',
      '用 browser 工具在 https://example.com 注册账号（用户名 xxx，邮箱 xxx）。遇到验证码或短信验证时停下来告诉我，我在手机「服务器浏览器」里处理完会说「继续」。',
      '我已经在服务器浏览器里登录了 xxx 网站。用 browser 工具打开订单页，把最近 20 条订单导出成 CSV 保存到工作区。'
    ];
  }

  @Builder
  installGuide() {
    SectionTitle({ text: '在宿主服务器上执行（root）' })
    CmdBox({ cmd: browserInstallCommand(false, false) })
    Text('国内访问 jsDelivr 不通时改用 GitHub：').fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
      .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
    CmdBox({ cmd: browserInstallCommand(true, false) })
    Text('同时装「经 DSH 宿主」上网用的本机代理（127.0.0.1:8888）：').fontSize(FontSize.CAPTION)
      .fontColor($r('app.color.text_tertiary')).padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
    CmdBox({ cmd: browserInstallCommand(false, true) })
    Text('或用统一扩展包 DSH Mobile Companion 一起装（服务器浏览器 + 凭据 + 连接器 + 终端）：').fontSize(FontSize.CAPTION)
      .fontColor($r('app.color.text_tertiary')).padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
    CmdBox({ cmd: companionInstallCommand(['all'], false, true) })
    Text('脚本自动识别 apt / dnf / yum（Debian、Ubuntu、CentOS/Rocky/Alma、openEuler、华为云 EulerOS；x86_64 / arm64），装 Xvfb + ' +
      'Chromium + x11vnc + 查看页 + Playwright MCP，全部注册为开机自启的 systemd 服务，端口只绑 127.0.0.1。约需 3–10 分钟。')
      .fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
      .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.XS }).width('100%')
    SectionTitle({ text: '常用管理命令' })
    CmdBox({ cmd: 'sudo dsh-browser status' })
    CmdBox({ cmd: 'sudo dsh-browser restart' })
    CmdBox({ cmd: 'sudo dsh-browser logs chromium' })
    Text('完整说明（GitHub）').fontSize(FontSize.ROW).fontColor($r('app.color.accent'))
      .padding({ left: Space.PAGE + Space.XS, top: Space.S, bottom: Space.S }).width('100%')
      .onClick(() => {
        openLinkOrCopy(this.ctx(), BROWSER_DOCS);
      })
  }

  @Builder
  usage() {
    if (this.mcpOk) {
      InfoBanner({
        text: 'Playwright MCP 已加到 DSH（服务器名 browser）。新建会话后 agent 会有 mcp__browser__* 工具（打开网页、点击、输入、截图、读取页面结构等）。',
        tone: 'ok'
      })
    } else {
      InfoBanner({
        text: '先把 Playwright MCP 加到 DSH：点下面的按钮（写入宿主 MCP 设置，即时生效），或在服务器上执行 sudo dsh-browser register-dsh 后重启 DSH。',
        tone: 'warn', actionText: '加到 DSH', onAction: () => {
          void this.addMcp();
        }
      })
    }
    SectionTitle({ text: '示例提示词（点按复制）' })
    ForEach(this.prompts(), (p: string) => {
      Text(p)
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_primary'))
        .padding(Space.M)
        .backgroundColor($r('app.color.surface_raised'))
        .borderRadius(Radius.ROW)
        .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XS, bottom: Space.XS })
        .onClick(() => {
          copyText(p, '已复制');
        })
    }, (p: string) => p)
    Text('agent 与你操作的是同一个浏览器、同一套 cookie：你在这里登录过的网站，agent 直接就是登录状态。agent 的工具调用可能需要你在聊天里批准。')
      .fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
      .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.XS, bottom: Space.L }).width('100%')
  }

  @Builder
  sheet() {
    Column() {
      Column() {
        Text(this.panel === 'status' ? '服务器浏览器状态' : (this.panel === 'install' ? '服务器端安装与管理' : '让 DSH agent 用服务器浏览器'))
          .fontSize(FontSize.HEADER).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_primary')).width('100%')
        Scroll() {
          Column() {
            if (this.panel === 'status') {
              ForEach(this.statusLines(), (l: string) => {
                Text(l).fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary')).width('100%')
                  .margin({ top: Space.XS })
              }, (l: string) => l)
            } else if (this.panel === 'install') {
              this.installGuide()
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
          Button('关闭')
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
  toolbar() {
    Scroll() {
      Row({ space: Space.S }) {
        StatusChip({ text: this.chip(), tone: this.stage === 'ready' ? 'ok' : (this.stage === 'connecting' ? 'neutral' : 'bad') })
        Text('状态').fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).onClick(() => {
          void this.refreshStatus();
          this.panel = 'status';
        })
        if (this.mcpOk) {
          StatusChip({ text: '已接入 DSH', tone: 'ok' })
        } else {
          Text('加到 DSH').fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).onClick(() => {
            void this.addMcp();
          })
        }
        Text('怎么让 agent 用').fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).onClick(() => {
          this.panel = 'usage';
        })
        Text('安装 / 管理').fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).onClick(() => {
          this.panel = 'install';
        })
        Text('复制诊断').fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).onClick(() => {
          copyText(`server-browser ${BROWSER_WEB_PORT}: stage=${this.stage} ${this.err} ${this.loadError}`, '已复制诊断信息');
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
          title: '服务器浏览器', subtitle: this.status && this.status.activeUrl ? this.status.activeUrl : '经 DSH 加密通道查看与操作',
          actionText: '刷新',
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
        this.toolbar()
        if (this.stage === 'connecting') {
          Column() {
            LoadingProgress().width(36).height(36)
            Text(this.step).fontSize(FontSize.SECTION).fontColor($r('app.color.text_tertiary')).margin({ top: Space.S })
          }
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.viewing) {
          if (this.loadError) {
            InfoBanner({ text: '查看页加载失败：' + this.loadError, tone: 'error', actionText: '重试', onAction: () => {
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
              if (this.stage === 'pipe-failed') {
                InfoBanner({ text: '没能经加密通道连到宿主：' + this.err, tone: 'error', actionText: '重试', onAction: () => {
                  void this.connect();
                } })
                Text('服务器浏览器走的是预览管道（宿主插件 /preview）。经中转时中转 nginx 需放行 WebSocket 升级。')
                  .fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
                  .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
                this.installGuide()
              } else if (this.stage === 'not-installed') {
                EmptyState({
                  glyph: '◉', title: '服务器浏览器未安装',
                  text: `宿主服务器上还没有运行服务器浏览器（localhost:${BROWSER_WEB_PORT} 没有响应）。`
                })
                this.installGuide()
                Button('装好了，重新检测')
                  .fontSize(FontSize.ROW)
                  .backgroundColor($r('app.color.accent'))
                  .fontColor($r('app.color.text_on_accent'))
                  .margin({ top: Space.M, bottom: Space.XXL })
                  .onClick(() => {
                    void this.connect();
                  })
              } else if (this.stage === 'degraded') {
                InfoBanner({ text: '服务器浏览器已安装，但有服务没在运行：', tone: 'warn' })
                ForEach(this.statusLines(), (l: string) => {
                  Text(l).fontSize(FontSize.SECTION).fontFamily(MONO_FONT).fontColor($r('app.color.text_secondary'))
                    .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: 2 }).width('100%')
                }, (l: string) => l)
                Text('在服务器上执行 sudo dsh-browser status 查看，sudo dsh-browser restart 重启，sudo dsh-browser logs chromium 看日志。')
                  .fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
                  .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.S }).width('100%')
                Row({ space: Space.S }) {
                  Button('重新检测')
                    .fontSize(FontSize.ROW)
                    .backgroundColor($r('app.color.accent'))
                    .fontColor($r('app.color.text_on_accent'))
                    .onClick(() => {
                      void this.connect();
                    })
                  Button('仍然打开画面')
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
    }
    .width('100%')
    .height('100%')
  }
}
