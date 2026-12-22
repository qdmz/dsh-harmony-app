/**
 * 内置浏览器（1.0.9，对照安卓 BrowserScreen 的可用子集）。
 *
 * 已实现：地址栏输入网址/搜索词、后退/前进/刷新/停止、加载进度、书签
 * （增删+列表，存 setting JSON）、历史（记录+列表+清空，存 setting JSON）、
 * 电脑网页版快捷入口（跳 HostWebPage 现取一次性令牌，不在本页复制令牌逻辑）、
 * 系统浏览器打开（openLink）。
 *
 * 1.1.0：对齐安卓 BrowserUrl.classify 的一部分——地址栏输入纯数字（端口）或 localhost / 127.0.0.1 的网址时，
 * 经加密预览管道打开电脑上的这个端口（先试握 15 秒，失败给原因与修法，不再白屏）；本机端口尽量与电脑端口同号，
 * dev server 生成的绝对地址才能闭环。只对主文档错误报错（子资源失败不当整页失败）。
 *
 * 与安卓版的差异（如实写明，不假装等价）：私网地址仍是手机直连；安卓版的「经 DSH 宿主 HTTP 代理」公网线路
 * （WebView ProxyOverride）没有；DSH 网页版请走 HostWebPage（网页版，经预览管道），宿主 Chromium 走服务器浏览器页。
 * 安卓版的桌面 UA 切换未移植。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { webview } from '@kit.ArkWeb';
import { getSetting, putSetting } from '../common/Store';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { PageHeader } from '../components/Ui';
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay } from '../components/NavDrawer';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { ApiError } from '../common/Models';
import { HANDSHAKE_MS, LocalPipeProxy, handshakeHint, probePipe } from '../common/PreviewPipe';

interface BrowserParams {
  url?: string;
}

interface BrowserEntry {
  t: string;
  u: string;
  at: number;
}

const KEY_BOOKMARKS: string = 'browser_bookmarks_v1';
const KEY_HISTORY: string = 'browser_history_v1';
const MAX_BOOKMARKS: number = 200;
const MAX_HISTORY: number = 60;

@Entry
@Component
struct BrowserPage {
  @State showDrawer: boolean = false;
  @State address: string = '';
  @State currentUrl: string = '';
  @State pageTitle: string = '';
  @State progress: number = 0;
  @State loading: boolean = false;
  @State errorText: string = '';
  @State panel: string = ''; // '' | 'bookmarks' | 'history'
  @State bookmarks: BrowserEntry[] = [];
  @State history: BrowserEntry[] = [];
  @State canBack: boolean = false;
  @State canForward: boolean = false;
  @State bookmarked: boolean = false;
  private controller: webview.WebviewController = new webview.WebviewController();
  private attached: boolean = false;
  private pendingUrl: string = '';
  /** 1.1.0：localhost:<端口> 经加密预览管道。 */
  private client: ApiClient | null = null;
  private preview: LocalPipeProxy | null = null;

  aboutToDisappear(): void {
    const p: LocalPipeProxy | null = this.preview;
    this.preview = null;
    if (p) {
      void p.stop();
    }
  }

  /** localhost / 127.0.0.1 的网址 → 端口；不是返回 0。 */
  private previewPort(url: string): number {
    const m: RegExpMatchArray | null = url.match(new RegExp('^http://(localhost|127\\.0\\.0\\.1)(:(\\d{1,5}))?(/|$|\\?|#)'));
    if (!m) {
      return 0;
    }
    const port: number = m[3] ? Number(m[3]) : 80;
    return port > 0 && port <= 65535 ? port : 0;
  }

  /** 经预览管道打开电脑上的 localhost:<port>：试握 → 开本机代理（尽量同号）→ 加载。 */
  private async openPreview(url: string, port: number): Promise<void> {
    if (this.preview && this.preview.localPort === port && this.preview.targetPort !== port) {
      // 地址栏里是本机代理自己的地址（同号端口被占用时的回落端口）：直接加载
      this.controller.loadUrl(url);
      return;
    }
    if (!this.client) {
      this.client = await openClient(this.ctx());
    }
    if (!this.client) {
      this.errorText = T('br_preview_not_paired');
      this.loading = false;
      return;
    }
    const client: ApiClient = this.client;
    this.errorText = '';
    this.loading = true;
    try {
      if (!this.preview || this.preview.targetPort !== port) {
        const err: ApiError | null = await probePipe(client, port, false, HANDSHAKE_MS);
        if (err) {
          const hint: string = handshakeHint(err.httpStatus, err.code);
          this.errorText = T('pp_page_title') + '：' + err.message + (hint ? '\n' + hint : '');
          this.loading = false;
          return;
        }
        if (this.preview) {
          await this.preview.stop();
          this.preview = null;
        }
        let p: LocalPipeProxy = new LocalPipeProxy(client, port, false, port);
        try {
          await p.start();
        } catch (e) {
          // 同号端口被占用：退到任意端口（绝对地址可能不闭环）
          p = new LocalPipeProxy(client, port, false);
          await p.start();
        }
        this.preview = p;
      }
      const local: LocalPipeProxy = this.preview as LocalPipeProxy;
      const rest: string = url.replace(new RegExp('^http://[^/?#]+'), '');
      const target: string = `http://localhost:${local.localPort}${rest ? rest : '/'}`;
      if (this.attached) {
        this.controller.loadUrl(target);
      } else {
        this.pendingUrl = target;
      }
    } catch (e) {
      this.errorText = e instanceof ApiError ? (e as ApiError).userText() : (e as Error).message;
      this.loading = false;
    }
  }

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    this.bookmarks = await this.loadEntries(KEY_BOOKMARKS);
    this.history = await this.loadEntries(KEY_HISTORY);
    const params = router.getParams() as BrowserParams;
    if (params && params.url) {
      this.openUrl(this.normalize(params.url));
    }
  }

  /** 系统返回键：网页能后退就先退网页，否则退出本页。 */
  onBackPress(): boolean {
    if (this.panel) {
      this.panel = '';
      return true;
    }
    if (this.currentUrl && this.safeAccessBackward()) {
      this.controller.backward();
      return true;
    }
    return false;
  }

  private async loadEntries(key: string): Promise<BrowserEntry[]> {
    const raw: string = await getSetting(this.ctx(), key, '[]');
    try {
      const arr: Object = JSON.parse(raw) as Object;
      if (Array.isArray(arr)) {
        return arr as BrowserEntry[];
      }
    } catch (e) {
      // 损坏按空处理，不崩页
    }
    return [];
  }

  private saveBookmarks(): void {
    void putSetting(this.ctx(), KEY_BOOKMARKS, JSON.stringify(this.bookmarks.slice(0, MAX_BOOKMARKS)));
  }

  private saveHistory(): void {
    void putSetting(this.ctx(), KEY_HISTORY, JSON.stringify(this.history.slice(0, MAX_HISTORY)));
  }

  /**
   * 地址栏输入归一化：带协议原样；本机/私网补 http；像域名补 https；
   * 其余当搜索词走必应（安卓版此处报错，鸿蒙版按任务要求支持搜索）。
   */
  private normalize(raw: string): string {
    const text: string = raw.trim();
    if (!text) {
      return '';
    }
    if (text.startsWith('http://') || text.startsWith('https://')) {
      return text;
    }
    if (new RegExp('^\\d{1,5}$').test(text)) {
      return `http://localhost:${text}/`;
    }
    const host: string = text.split('/')[0].split(':')[0].toLowerCase();
    const local: boolean = host === 'localhost' || host.startsWith('127.') || host.startsWith('192.168.') ||
      host.startsWith('10.') || host.endsWith('.local');
    if (local) {
      return 'http://' + text;
    }
    const domainLike: boolean = text.indexOf(' ') < 0 && host.indexOf('.') > 0;
    if (domainLike) {
      return 'https://' + text;
    }
    return 'https://www.bing.com/search?q=' + encodeURIComponent(text);
  }

  private openUrl(url: string): void {
    if (!url) {
      promptAction.showToast({ message: T('enter_a_url_first') });
      return;
    }
    this.panel = '';
    this.errorText = '';
    this.currentUrl = url;
    this.address = url;
    this.pageTitle = '';
    this.loading = true;
    this.progress = 0;
    this.refreshNavState();
    const port: number = this.previewPort(url);
    if (port > 0) {
      void this.openPreview(url, port);
      return;
    }
    if (this.attached) {
      this.controller.loadUrl(url);
    } else {
      // Web 组件还没挂上控制器时 loadUrl 会抛 17100001，先排队，挂上后冲刷。
      this.pendingUrl = url;
    }
  }

  private openAddress(): void {
    this.openUrl(this.normalize(this.address));
  }

  private safeAccessBackward(): boolean {
    try {
      return this.attached && this.controller.accessBackward();
    } catch (e) {
      return false;
    }
  }

  private safeAccessForward(): boolean {
    try {
      return this.attached && this.controller.accessForward();
    } catch (e) {
      return false;
    }
  }

  private refreshNavState(): void {
    this.canBack = this.safeAccessBackward();
    this.canForward = this.safeAccessForward();
    this.bookmarked = this.currentUrl.length > 0 &&
      this.bookmarks.some((e: BrowserEntry) => e.u === this.currentUrl);
  }

  private recordHistory(url: string): void {
    if (!url || url === 'about:blank') {
      return;
    }
    const title: string = this.pageTitle ? this.pageTitle : url;
    const rest: BrowserEntry[] = this.history.filter((e: BrowserEntry) => e.u !== url);
    const entry: BrowserEntry = { t: title, u: url, at: Date.now() };
    this.history = [entry].concat(rest).slice(0, MAX_HISTORY);
    this.saveHistory();
  }

  private toggleBookmark(): void {
    if (!this.currentUrl) {
      promptAction.showToast({ message: T('br_no_page') });
      return;
    }
    if (this.bookmarked) {
      this.bookmarks = this.bookmarks.filter((e: BrowserEntry) => e.u !== this.currentUrl);
      promptAction.showToast({ message: T('br_bookmark_removed') });
    } else {
      const entry: BrowserEntry = {
        t: this.pageTitle ? this.pageTitle : this.currentUrl,
        u: this.currentUrl,
        at: Date.now()
      };
      this.bookmarks = [entry].concat(this.bookmarks).slice(0, MAX_BOOKMARKS);
      promptAction.showToast({ message: T('br_bookmark_added') });
    }
    this.saveBookmarks();
    this.refreshNavState();
  }

  private removeBookmark(url: string): void {
    this.bookmarks = this.bookmarks.filter((e: BrowserEntry) => e.u !== url);
    this.saveBookmarks();
    this.refreshNavState();
  }

  private clearHistory(): void {
    this.history = [];
    this.saveHistory();
    promptAction.showToast({ message: T('br_history_cleared') });
  }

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

  private timeText(at: number): string {
    const d: Date = new Date(at);
    const pad = (n: number): string => n < 10 ? '0' + n.toString() : n.toString();
    return (d.getMonth() + 1).toString() + '-' + pad(d.getDate()) + ' ' +
      pad(d.getHours()) + ':' + pad(d.getMinutes());
  }

  @Builder
  toolChip(label: string, enabled: boolean, action: () => void) {
    Text(label)
      .fontSize(FontSize.COMPACT)
      .fontColor(enabled ? $r('app.color.text_primary') : $r('app.color.disabled_text'))
      .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
      .backgroundColor($r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .margin({ right: Space.XS })
      .onClick(() => {
        if (enabled) {
          action();
        }
      })
  }

  @Builder
  entryRow(entry: BrowserEntry, removable: boolean) {
    Row() {
      Column() {
        Text(entry.t ? entry.t : entry.u)
          .fontSize(FontSize.ROW)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(entry.u + ' · ' + this.timeText(entry.at))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .onClick(() => {
        this.openUrl(entry.u);
      })
      if (removable) {
        Text('✕')
          .fontSize(FontSize.ROW)
          .fontColor($r('app.color.text_tertiary'))
          .width(Size.ICON_HIT)
          .height(Size.ICON_HIT)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.removeBookmark(entry.u);
          })
      }
    }
    .width('100%')
    .padding({ left: Space.PAGE, right: Space.S, top: Space.S, bottom: Space.S })
  }

  @Builder
  startPanel() {
    Scroll() {
      Column() {
        Text(T('br_start_hint'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M, bottom: Space.S })

        Column() {
          Text(T('br_open_host_web'))
            .fontSize(FontSize.ROW)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.accent'))
          Text(T('br_host_web_sub'))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: Space.XXS })
        }
        .alignItems(HorizontalAlign.Start)
        .padding(Space.M)
        .backgroundColor($r('app.color.surface'))
        .borderRadius(Radius.ROW)
        .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.S })
        .onClick(() => {
          router.pushUrl({ url: 'pages/HostWebPage', params: { 'mode': 'host' } });
        })

        if (this.bookmarks.length > 0) {
          Text(T('br_bookmarks'))
            .fontSize(FontSize.COMPACT)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.section_text'))
            .width('100%')
            .padding({ left: Space.PAGE, top: Space.M, bottom: Space.XS })
          ForEach(this.bookmarks, (e: BrowserEntry) => {
            this.entryRow(e, true)
          }, (e: BrowserEntry) => 'bm-' + e.u)
        }

        if (this.history.length > 0) {
          Text(T('br_recent'))
            .fontSize(FontSize.COMPACT)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.section_text'))
            .width('100%')
            .padding({ left: Space.PAGE, top: Space.M, bottom: Space.XS })
          ForEach(this.history.slice(0, 10), (e: BrowserEntry) => {
            this.entryRow(e, false)
          }, (e: BrowserEntry) => 'hi-' + e.u)
        }

        Text(T('br_route_note'))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.L, bottom: Space.L })
      }
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg'))
  }

  @Builder
  listPanel() {
    Column() {
      Row() {
        Text(this.panel === 'bookmarks' ? T('br_bookmarks') : T('br_history'))
          .fontSize(FontSize.ROW)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        if (this.panel === 'history' && this.history.length > 0) {
          Text(T('br_clear_history'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.danger'))
            .padding(Space.S)
            .onClick(() => {
              this.clearHistory();
            })
        }
        Text(T('br_close'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            this.panel = '';
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.S, top: Space.S, bottom: Space.XS })

      Scroll() {
        Column() {
          if (this.panel === 'bookmarks') {
            if (this.bookmarks.length === 0) {
              Text(T('br_no_bookmarks'))
                .fontSize(FontSize.COMPACT)
                .fontColor($r('app.color.text_tertiary'))
                .width('100%')
                .padding(Space.PAGE)
            }
            ForEach(this.bookmarks, (e: BrowserEntry) => {
              this.entryRow(e, true)
            }, (e: BrowserEntry) => 'bm-' + e.u)
          } else {
            if (this.history.length === 0) {
              Text(T('br_no_history'))
                .fontSize(FontSize.COMPACT)
                .fontColor($r('app.color.text_tertiary'))
                .width('100%')
                .padding(Space.PAGE)
            }
            ForEach(this.history, (e: BrowserEntry) => {
              this.entryRow(e, false)
            }, (e: BrowserEntry) => 'hi-' + e.u + '-' + e.at.toString())
          }
        }
        .width('100%')
      }
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg'))
  }

  build() {
    Stack() {
    Column() {
      PageHeader({
        showMenu: true, onMenu: () => { this.showDrawer = true; },
        title: T('br_title'),
        subtitle: this.pageTitle ? this.pageTitle : T('br_subtitle'),
        actionText: '',
        onBack: () => {
          router.back();
        }
      })

      Row() {
        TextInput({ placeholder: T('br_addr_hint'), text: this.address })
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
          this.toolChip('‹ ' + T('back'), this.canBack, () => {
            this.controller.backward();
          })
          this.toolChip(T('br_forward') + ' ›', this.canForward, () => {
            this.controller.forward();
          })
          if (this.loading) {
            this.toolChip('✕ ' + T('br_stop'), true, () => {
              try {
                this.controller.stop();
              } catch (e) {
                // 停止失败不打扰用户，进度条会在页面结束事件里收掉
              }
              this.loading = false;
              this.progress = 0;
            })
          } else {
            this.toolChip('↻ ' + T('refresh'), this.currentUrl.length > 0, () => {
              this.errorText = '';
              this.controller.refresh();
            })
          }
          this.toolChip(this.bookmarked ? '★' : '☆', this.currentUrl.length > 0, () => {
            this.toggleBookmark();
          })
          this.toolChip(T('br_bookmarks'), true, () => {
            this.panel = this.panel === 'bookmarks' ? '' : 'bookmarks';
          })
          this.toolChip(T('br_history'), true, () => {
            this.panel = this.panel === 'history' ? '' : 'history';
          })
          this.toolChip(T('computer_web_ui'), true, () => {
            router.pushUrl({ url: 'pages/HostWebPage', params: { 'mode': 'host' } });
          })
          this.toolChip(T('open_in_system_browser'), true, () => {
            this.openInSystemBrowser();
          })
        }
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')

      if (this.loading) {
        Row() {
          Column()
            .width(this.progress.toString() + '%')
            .height(2)
            .backgroundColor($r('app.color.accent'))
        }
        .width('100%')
        .height(2)
        .backgroundColor($r('app.color.divider'))
        Text(TF('br_loading', this.progress))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .padding({ left: Space.PAGE, top: Space.XS })
      }

      if (this.errorText) {
        Text(this.errorText)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.danger'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.S })
      }

      Stack() {
        Web({ src: 'about:blank', controller: this.controller })
          .width('100%')
          .height('100%')
          .javaScriptAccess(true)
          .domStorageAccess(true)
          .onControllerAttached(() => {
            this.attached = true;
            if (this.pendingUrl) {
              const url: string = this.pendingUrl;
              this.pendingUrl = '';
              this.controller.loadUrl(url);
            }
          })
          .onPageBegin((event) => {
            if (event && event.url && event.url !== 'about:blank') {
              this.loading = true;
              this.errorText = '';
              this.currentUrl = event.url;
              this.address = event.url;
            }
          })
          .onProgressChange((event) => {
            if (event) {
              this.progress = event.newProgress;
              if (event.newProgress >= 100) {
                this.loading = false;
              }
            }
          })
          .onTitleReceive((event) => {
            if (event && event.title) {
              this.pageTitle = event.title;
            }
          })
          .onPageEnd((event) => {
            this.loading = false;
            this.progress = 0;
            if (event && event.url && event.url !== 'about:blank') {
              this.currentUrl = event.url;
              this.address = event.url;
              this.recordHistory(event.url);
            }
            this.refreshNavState();
          })
          .onErrorReceive((event: OnErrorReceiveEvent) => {
            if (event && event.request && !event.request.isMainFrame()) {
              return; // 子资源失败不当整页失败
            }
            this.loading = false;
            this.progress = 0;
            this.errorText = T('the_page_failed_to_open_check_the') +
              (event && event.error ? ` (${event.error.getErrorInfo()})` : '');
            this.refreshNavState();
          })

        if (this.panel) {
          this.listPanel()
        } else if (!this.currentUrl) {
          this.startPanel()
        }
      }
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
      NavDrawerOverlay({ current: 'pages/BrowserPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
