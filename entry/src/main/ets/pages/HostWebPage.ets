/**
 * 网页版 / 浏览器页（1.1.0 对齐安卓 1.0.5 内置浏览器修复）。
 *
 * 网页版：经加密通道 GET /api/mobile/v1/host-web 拿宿主 web 端口与一次性登录令牌，
 * 再经加密预览管道（mode=webapp）在手机本机开回环代理，ArkWeb 打开 http://localhost:<web 端口>/?token=…。
 * 每一步都有状态与超时：
 *  1. /host-web 15 秒没回 → 「电脑没有回复」；available=false 按 reason 说明；
 *  2. 先试握一条管道（probePipe，15 秒），失败按码分类（preview-http-<码> / preview-eof / preview-network /
 *     preview-timeout）给原因与修法（中转 nginx 需放行 WebSocket 升级等），不再把白屏交给用户；
 *  3. 本机端口必须与电脑 web 端口同号（网页版用 Origin 比对 localhost:<web 端口>，不同号主脚本 403 → 白屏）；
 *  4. 页面加载完 3 秒 / 8 秒检查 body 是否空白，空白给警告条；只对主文档错误报错（子资源错误只记进诊断）；
 *  5. 工具栏常驻「复制诊断」（步骤、线路、管道统计、子资源错误）。
 * 令牌是凭据：只活在内存里，不落盘、不进日志与诊断，地址栏只显示到端口。
 * 管道不通时不再悄悄回落到「中转源站 + 端口」的旧拼法（那条路必然白屏）。
 *
 * 浏览器：地址栏输入任意网址在同一 Web 组件里打开（手机直连）；「系统浏览器」交给系统浏览器。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { webview } from '@kit.ArkWeb';
import { ApiClient } from '../common/ApiClient';
import { ApiError, DeviceIdentity, HostSession, HostWebInfo } from '../common/Models';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { HANDSHAKE_MS, LocalPipeProxy, handshakeHint, probePipe } from '../common/PreviewPipe';
import { copyText } from '../common/Util';
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay, NavMenuButton } from '../components/NavDrawer';
import { InfoBanner } from '../components/Ui';

interface HostWebParams {
  mode?: string; // 'host' (default, host web UI) | 'browser' (blank browser)
}

/** 页面是否渲染出内容（对齐安卓 BLANK_JS）：返回「文字数,元素数,媒体数,readyState」或 nobody。 */
const BLANK_JS: string = '(function(){try{var b=document.body;if(!b)return "nobody";' +
  'var skip={SCRIPT:1,STYLE:1,LINK:1,META:1,NOSCRIPT:1,TEMPLATE:1};var n=0,all=b.getElementsByTagName("*");' +
  'for(var i=0;i<all.length;i++){if(!skip[all[i].tagName])n++;}var t=(b.innerText||"").trim().length;' +
  'var m=b.querySelectorAll("img,canvas,svg,video,iframe,input,button").length;' +
  'return t+","+n+","+m+","+document.readyState;}catch(e){return "err:"+e;}})()';

/** 「t,n,m,ready」判空白：几乎没字、没媒体、元素很少。 */
function looksBlank(v: string): boolean {
  const s: string = v.replace(/^"|"$/g, '');
  if (s === 'nobody') {
    return true;
  }
  const p: string[] = s.split(',');
  if (p.length < 3) {
    return false;
  }
  const t: number = Number(p[0]);
  const n: number = Number(p[1]);
  const m: number = Number(p[2]);
  return !isNaN(t) && !isNaN(n) && !isNaN(m) && t < 3 && m === 0 && n <= 8;
}

const HOST_WEB_TIMEOUT_MS: number = 15000;

@Entry
@Component
struct HostWebPage {
  @State showDrawer: boolean = false;
  @State address: string = '';
  @State currentUrl: string = '';
  @State statusText: string = '';
  @State loading: boolean = false;
  /** 打开失败卡：标题 / 详情 / 码 / 修法。 */
  @State failTitle: string = '';
  @State failDetail: string = '';
  @State failCode: string = '';
  @State failHint: string = '';
  @State blank: boolean = false;
  @State progress: number = 0;
  @State steps: string[] = [];
  private blankInfo: string = '';
  private subErrors: string[] = [];
  private hostWebLine: string = '';
  private pageGen: number = 0;
  private client: ApiClient | null = null;
  private controller: webview.WebviewController = new webview.WebviewController();
  private attached: boolean = false;
  private pendingUrl: string = '';
  /** 当前页是不是宿主网页版（地址栏显示时要遮掉令牌）。 */
  private isHostWeb: boolean = false;
  /** 网页版经加密预览管道（mode=webapp）打开；本机端口与电脑 web 端口同号。 */
  private webProxy: LocalPipeProxy | null = null;

  aboutToDisappear(): void {
    const p: LocalPipeProxy | null = this.webProxy;
    this.webProxy = null;
    if (p) {
      void p.stop();
    }
  }

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  private step(msg: string): void {
    const d: Date = new Date();
    const pad = (n: number): string => n < 10 ? '0' + n.toString() : n.toString();
    const line: string = `${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())} ${msg}`;
    this.steps = this.steps.concat([line]).slice(-40);
    this.statusText = msg;
  }

  private clearFailure(): void {
    this.failTitle = '';
    this.failDetail = '';
    this.failCode = '';
    this.failHint = '';
    this.blank = false;
    this.blankInfo = '';
    this.subErrors = [];
  }

  private fail(title: string, e: Object | null, hint: string): void {
    let code: string = '';
    let detail: string = '';
    if (e instanceof ApiError) {
      code = (e as ApiError).code;
      detail = (e as ApiError).userText();
    } else if (e instanceof Error) {
      detail = (e as Error).message;
    } else if (typeof e === 'string') {
      detail = e as string;
    }
    this.failTitle = title;
    this.failDetail = detail;
    this.failCode = code;
    this.failHint = hint;
    this.statusText = '';
    this.step('✗ ' + title + (detail ? '：' + detail : ''));
  }

  private load(url: string): void {
    this.currentUrl = url;
    this.pageGen++;
    if (this.attached) {
      try {
        this.controller.loadUrl(url);
      } catch (e) {
        this.pendingUrl = url;
      }
    } else {
      this.pendingUrl = url;
    }
  }

  async aboutToAppear(): Promise<void> {
    const ctx = this.ctx();
    const session: HostSession | null = await loadHostSession(ctx);
    if (!session) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, T('device_name_harmonyos_phone'));
    this.client = new ApiClient(ctx, session, identity, (s: HostSession) => {
      void saveHostSession(ctx, s);
    });
    const params = router.getParams() as HostWebParams;
    if (!params || params.mode !== 'browser') {
      await this.openHostWeb();
    } else {
      this.statusText = T('enter_a_url_and_tap_open_or_tap_web');
    }
  }

  private withTimeout<R>(p: Promise<R>, ms: number, msg: string): Promise<R> {
    return new Promise<R>((resolve, reject) => {
      const timer: number = setTimeout(() => {
        reject(new ApiError(0, 'timeout', msg));
      }, ms);
      p.then((v: R) => {
        clearTimeout(timer);
        resolve(v);
      }).catch((err: Error) => {
        clearTimeout(timer);
        reject(err);
      });
    });
  }

  /** 取入口 → 试握管道 → 开本机代理（同号）→ 加载。任何一步失败都给错误卡，不留白屏。 */
  async openHostWeb(): Promise<void> {
    if (!this.client || this.loading) {
      return;
    }
    const client: ApiClient = this.client;
    this.loading = true;
    this.clearFailure();
    this.step(T('hw_step_host_web'));
    try {
      let info: HostWebInfo;
      try {
        info = await this.withTimeout<HostWebInfo>(client.getHostWeb(), HOST_WEB_TIMEOUT_MS, T('hw_host_web_timeout'));
      } catch (e) {
        this.fail(e instanceof ApiError && (e as ApiError).code === 'timeout' ? T('hw_no_reply') : T('hw_cant_open'),
          e as Object, '');
        return;
      }
      this.hostWebLine = `available=${info.available} port=${info.port} reason=${info.reason || '—'} token=` +
        (info.token ? `(${info.token.length} chars)` : '—');
      if (!info.available) {
        const reason: string = info.reason === 'no-port' ? T('hw_reason_no_port') :
          (info.reason === 'no-launch-token' ? T('hw_reason_no_token') :
            TF('the_web_ui_on_the_computer_is', info.reason ? info.reason : T('the_host_gave_no_reason')));
        this.fail(T('hw_cant_open'), reason, T('open_the_web_ui_on_the_computer_or'));
        return;
      }
      if (info.port <= 0 || !info.token) {
        this.fail(T('hw_cant_open'), T('can_t_build_the_web_ui_address_no'), '');
        return;
      }
      this.step(TF('hw_step_port', info.port));
      this.step(TF('hw_step_probe', info.port));
      const t0: number = Date.now();
      const perr: ApiError | null = await probePipe(client, info.port, true, HANDSHAKE_MS);
      if (perr) {
        this.fail(perr.code === 'preview-timeout' ? T('hw_probe_timeout') : T('pp_page_title'), perr,
          handshakeHint(perr.httpStatus, perr.code));
        return;
      }
      this.step(TF('hw_step_probe_ok', Date.now() - t0));
      if (!this.webProxy || this.webProxy.targetPort !== info.port) {
        if (this.webProxy) {
          await this.webProxy.stop();
          this.webProxy = null;
        }
        const p: LocalPipeProxy = new LocalPipeProxy(client, info.port, true, info.port);
        try {
          await p.start();
        } catch (e) {
          this.fail(T('hw_cant_open'), e as Object, '');
          return;
        }
        this.webProxy = p;
      }
      const url: string = `http://localhost:${info.port}/?token=${encodeURIComponent(info.token)}`;
      this.isHostWeb = true;
      // 地址栏只显示到端口，不把一次性令牌摆在界面上。
      this.address = `http://localhost:${info.port}/`;
      this.step(T('opening_the_web_ui_on_the_computer'));
      this.load(url);
    } finally {
      this.loading = false;
    }
  }

  /** 地址栏输入 → 归一化后打开。无协议时：本机/私网地址补 http，其余补 https。 */
  private normalize(raw: string): string {
    const text: string = raw.trim();
    if (!text) {
      return '';
    }
    if (text.startsWith('http://') || text.startsWith('https://')) {
      return text;
    }
    const host: string = text.split('/')[0].split(':')[0].toLowerCase();
    const local: boolean = host === 'localhost' || host.startsWith('127.') || host.startsWith('192.168.') ||
      host.startsWith('10.') || host.endsWith('.local');
    return (local ? 'http://' : 'https://') + text;
  }

  private openAddress(): void {
    const url: string = this.normalize(this.address);
    if (!url) {
      promptAction.showToast({ message: T('enter_a_url_first') });
      return;
    }
    // 网页版已开着时，地址栏里的 localhost:<web 端口> 就是它自己，直接刷新而不是当外部网址
    if (this.isHostWeb && this.webProxy && url.startsWith(`http://localhost:${this.webProxy.targetPort}`)) {
      this.controller.refresh();
      return;
    }
    this.isHostWeb = false;
    this.clearFailure();
    this.address = url;
    this.step(T('opening'));
    this.load(url);
  }

  /** 当前地址交给系统浏览器。网页版地址带一次性令牌，只打开、不复制不分享。 */
  private openInSystemBrowser(): void {
    const url: string = this.currentUrl ? this.currentUrl : this.normalize(this.address);
    if (!url) {
      promptAction.showToast({ message: T('no_address_to_open') });
      return;
    }
    this.ctx().openLink(url).catch(() => {
      promptAction.showToast({ message: T('couldn_t_open_in_system_browser') });
    });
  }

  /** 诊断文本：不含令牌。 */
  private diagnostics(): string {
    const strip = (u: string): string => u.replace(/token=[^&#]*/g, 'token=…');
    let out: string = 'DSH HarmonyOS web UI diagnostics · ' + new Date().toISOString() + '\n';
    out += `address: ${strip(this.address)}\ncurrent: ${strip(this.currentUrl)}\nhost-web: ${this.hostWebLine || '—'}\n`;
    if (this.failTitle) {
      out += `open error: ${this.failCode || '—'} · ${this.failTitle} · ${this.failDetail}\n`;
    }
    if (this.blankInfo) {
      out += `render check: ${this.blankInfo}${this.blank ? ' (BLANK)' : ''}\n`;
    }
    out += '— preview proxy —\n' + (this.webProxy ? this.webProxy.diagnostics() : '—\n');
    if (this.subErrors.length > 0) {
      out += 'sub-resource errors:\n' + this.subErrors.slice(-15).map((x: string) => '  ' + x).join('\n') + '\n';
    }
    if (this.steps.length > 0) {
      out += 'steps:\n' + this.steps.slice(-15).map((x: string) => '  ' + strip(x)).join('\n') + '\n';
    }
    return out;
  }

  private copyDiag(): void {
    copyText(this.diagnostics(), T('diagnostics_copied'));
  }

  /** 加载完 3 秒、再 5 秒看 body；仍空白给警告。 */
  private checkBlank(gen: number): void {
    const waits: number[] = [3000, 5000];
    const run = (i: number): void => {
      setTimeout(() => {
        if (gen !== this.pageGen) {
          return;
        }
        this.controller.runJavaScript(BLANK_JS).then((v: string) => {
          if (gen !== this.pageGen) {
            return;
          }
          this.blankInfo = v;
          const isBlank: boolean = looksBlank(v);
          this.blank = isBlank;
          if (!isBlank) {
            return;
          }
          if (i + 1 < waits.length) {
            run(i + 1);
          } else {
            this.step(TF('hw_blank_step', v));
          }
        }).catch(() => {
          // 页面已切走
        });
      }, waits[i]);
    };
    run(0);
  }

  @Builder
  toolChip(label: string, action: () => void) {
    Text(label)
      .fontSize(FontSize.COMPACT)
      .fontColor($r('app.color.text_primary'))
      .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
      .backgroundColor($r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .margin({ right: Space.XS })
      .onClick(() => {
        action();
      })
  }

  @Builder
  failureCard() {
    Column() {
      Text(this.failTitle)
        .fontSize(FontSize.ROW)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.danger'))
        .width('100%')
      if (this.failDetail) {
        Text(this.failDetail + (this.failCode ? ` · ${this.failCode}` : ''))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_primary'))
          .margin({ top: Space.XS })
          .width('100%')
      }
      if (this.failHint) {
        Text(this.failHint)
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_secondary'))
          .margin({ top: Space.S })
          .copyOption(CopyOptions.LocalDevice)
          .width('100%')
      }
      Row({ space: Space.S }) {
        Button(T('retry'))
          .fontSize(FontSize.COMPACT)
          .height(32)
          .backgroundColor($r('app.color.accent'))
          .fontColor($r('app.color.text_on_accent'))
          .onClick(() => {
            void this.openHostWeb();
          })
        Button(T('copy_diagnostics'))
          .fontSize(FontSize.COMPACT)
          .height(32)
          .backgroundColor($r('app.color.accent_surface'))
          .fontColor($r('app.color.accent'))
          .onClick(() => {
            this.copyDiag();
          })
      }
      .margin({ top: Space.M })
      .width('100%')
    }
    .padding(Space.M)
    .backgroundColor($r('app.color.danger_surface'))
    .borderRadius(Radius.ROW)
    .margin({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
  }

  build() {
    Stack() {
    Column() {
      Row() {
        NavMenuButton({ onTap: () => { this.showDrawer = true; } })
        Text('‹')
          .fontSize(28)
          .fontColor($r('app.color.text_primary'))
          .width(Size.ICON_HIT)
          .height(Size.ICON_HIT)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            router.back();
          })
        Text(T('web_ui_browser'))
          .fontSize(FontSize.HEADER)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
      }
      .width('100%')
      .height(Size.HEADER)
      .padding({ left: Space.XS, right: Space.S })

      Row() {
        TextInput({ placeholder: T('enter_a_url_e_g_example_com'), text: this.address })
          .layoutWeight(1)
          .height(Size.INLINE)
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .onChange((v: string) => {
            this.address = v;
          })
          .onSubmit(() => {
            this.openAddress();
          })
        Text(T('open'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            this.openAddress();
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })

      Scroll() {
        Row() {
          this.toolChip(this.loading ? T('getting_entry') : T('computer_web_ui'), () => {
            void this.openHostWeb();
          })
          this.toolChip(T('back'), () => {
            try {
              this.controller.backward();
            } catch (e) {
              // 无可退
            }
          })
          this.toolChip(T('refresh'), () => {
            this.controller.refresh();
          })
          this.toolChip(T('copy_diagnostics'), () => {
            this.copyDiag();
          })
          this.toolChip(T('open_in_system_browser'), () => {
            this.openInSystemBrowser();
          })
        }
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')

      if (this.progress > 0 && this.progress < 100) {
        Progress({ value: this.progress, total: 100, type: ProgressType.Linear })
          .width('100%')
          .height(2)
          .color($r('app.color.accent'))
      }

      if (this.failTitle) {
        this.failureCard()
      } else if (this.blank) {
        InfoBanner({
          text: T('hw_blank_warn'),
          tone: 'warn',
          actionText: T('copy_diagnostics'),
          onAction: () => {
            this.copyDiag();
          }
        })
      } else if (this.statusText) {
        Text(this.statusText)
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }

      Web({ src: 'about:blank', controller: this.controller })
        .layoutWeight(1)
        .width('100%')
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .onControllerAttached(() => {
          this.attached = true;
          if (this.pendingUrl) {
            const u: string = this.pendingUrl;
            this.pendingUrl = '';
            this.controller.loadUrl(u);
          }
        })
        .onProgressChange((event) => {
          if (event) {
            this.progress = event.newProgress;
          }
        })
        .onTitleReceive((event) => {
          if (event && event.title && event.title.indexOf('DSH-PREVIEW-ERROR') >= 0) {
            this.step(T('pp_page_title'));
          }
        })
        .onPageEnd((event) => {
          if (event && event.url && event.url !== 'about:blank') {
            this.statusText = '';
            if (!this.isHostWeb) {
              this.currentUrl = event.url;
              this.address = event.url;
            }
            this.checkBlank(this.pageGen);
          }
        })
        .onErrorReceive((event: OnErrorReceiveEvent) => {
          const main: boolean = event && event.request ? event.request.isMainFrame() : true;
          const line: string = `ERR ${event ? event.error.getErrorCode() : 0} ${event ? event.error.getErrorInfo() : ''}` +
            (event && event.request ? ' · ' + event.request.getRequestUrl().replace(/token=[^&#]*/g, 'token=…').substring(0, 200) : '');
          if (!main) {
            // 子资源失败只记进诊断，不当整页失败（网页版正常时也有几条）
            this.subErrors = this.subErrors.concat([line]).slice(-40);
            return;
          }
          this.fail(this.isHostWeb ? T('the_web_ui_didn_t_open_the_current') : T('the_page_failed_to_open_check_the'),
            line, this.isHostWeb ? T('pp_hint_ws_upgrade') : '');
        })
        .onHttpErrorReceive((event: OnHttpErrorReceiveEvent) => {
          if (!event || !event.request || !event.response) {
            return;
          }
          const line: string = `HTTP ${event.response.getResponseCode()} · ` +
            event.request.getRequestUrl().replace(/token=[^&#]*/g, 'token=…').substring(0, 200);
          this.subErrors = this.subErrors.concat([line]).slice(-40);
        })
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
      NavDrawerOverlay({ current: 'pages/HostWebPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
