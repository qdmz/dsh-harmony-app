/**
 * 网页版 / 浏览器页。
 *
 * 网页版：经加密通道 GET /api/mobile/v1/host-web 拿宿主 web 端口与一次性登录令牌
 * （guarded，只有已配对设备拿得到），拼成地址在 ArkWeb 里以已登录身份打开。
 * 令牌是凭据：只活在内存里，不落盘、不进日志、地址栏不显示带令牌的完整地址；
 * 每次打开都现取（令牌一次性，旧地址重开大概率已失效，所以「网页版」按钮每次重新取）。
 * 宿主回 available=false 时如实显示原因，退回提示「请在电脑上打开网页版」。
 *
 * 浏览器：地址栏输入任意网址在同一 Web 组件里打开；「系统浏览器」把当前地址
 * 交给系统浏览器（openLink）。网页版地址也可用系统浏览器打开作为备选，
 * 但地址里带一次性令牌，打开后不要转发分享。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { webview } from '@kit.ArkWeb';
import { ApiClient } from '../common/ApiClient';
import { ApiError, DeviceIdentity, HostSession, HostWebInfo } from '../common/Models';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { LocalPipeProxy } from '../common/PreviewPipe';
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay, NavMenuButton } from '../components/NavDrawer';

interface HostWebParams {
  mode?: string; // 'host' (default, host web UI) | 'browser' (blank browser)
}

@Entry
@Component
struct HostWebPage {
  @State showDrawer: boolean = false;
  @State address: string = '';
  @State currentUrl: string = '';
  @State statusText: string = '';
  @State errorText: string = '';
  @State loading: boolean = false;
  private client: ApiClient | null = null;
  private controller: webview.WebviewController = new webview.WebviewController();
  /** 当前页是不是宿主网页版（地址栏显示时要遮掉令牌）。 */
  private isHostWeb: boolean = false;
  /** 1.0.6：网页版优先经加密预览管道（mode=webapp）打开，中转线路也能用；本机端口与电脑 web 端口同号。 */
  private webProxy: LocalPipeProxy | null = null;

  aboutToDisappear(): void {
    const p: LocalPipeProxy | null = this.webProxy;
    this.webProxy = null;
    if (p) {
      void p.stop();
    }
  }

  /** 经管道开网页版：返回 http://localhost:<web 端口>/?token=…；管道开不了返回空串（回落旧方式）。 */
  private async pipeUrl(info: HostWebInfo): Promise<string> {
    if (!this.client || info.port <= 0 || !info.token) {
      return '';
    }
    try {
      if (!this.webProxy || this.webProxy.targetPort !== info.port) {
        if (this.webProxy) {
          await this.webProxy.stop();
          this.webProxy = null;
        }
        const p: LocalPipeProxy = new LocalPipeProxy(this.client, info.port, true, info.port);
        await p.start();
        this.webProxy = p;
      }
      return `http://localhost:${info.port}/?token=${encodeURIComponent(info.token)}`;
    } catch (e) {
      return '';
    }
  }

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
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

  /** 现取一次性令牌并打开宿主网页版。取不到如实提示，不假装能开。 */
  async openHostWeb(): Promise<void> {
    if (!this.client || this.loading) {
      return;
    }
    this.loading = true;
    this.errorText = '';
    this.statusText = T('getting_the_web_ui_entry_from_the');
    try {
      const info: HostWebInfo = await this.client.getHostWeb();
      if (!info.available) {
        this.statusText = '';
        this.errorText = TF('the_web_ui_on_the_computer_is', info.reason ? info.reason : T('the_host_gave_no_reason')) +
          T('open_the_web_ui_on_the_computer_or');
        return;
      }
      let url: string = await this.pipeUrl(info);
      if (!url) {
        url = this.client.hostWebUrl(info);
      }
      if (!url) {
        this.statusText = '';
        this.errorText = T('can_t_build_the_web_ui_address_no');
        return;
      }
      this.isHostWeb = true;
      this.currentUrl = url;
      // 地址栏只显示到端口，不把一次性令牌摆在界面上。
      const q: number = url.indexOf('?');
      this.address = q > 0 ? url.substring(0, q) : url;
      this.statusText = T('opening_the_web_ui_on_the_computer');
      this.controller.loadUrl(url);
    } catch (e) {
      this.statusText = '';
      this.errorText = e instanceof ApiError ? e.userText() : T('couldn_t_get_the_web_entry');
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
    this.isHostWeb = false;
    this.errorText = '';
    this.currentUrl = url;
    this.address = url;
    this.statusText = T('opening');
    this.controller.loadUrl(url);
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

      Row() {
        this.toolChip(this.loading ? T('getting_entry') : T('computer_web_ui'), () => {
          void this.openHostWeb();
        })
        this.toolChip(T('open_in_system_browser'), () => {
          this.openInSystemBrowser();
        })
        this.toolChip(T('back'), () => {
          this.controller.backward();
        })
        this.toolChip(T('refresh'), () => {
          this.controller.refresh();
        })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })

      if (this.errorText) {
        Text(this.errorText)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.danger'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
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
        .onPageEnd((event) => {
          if (event && event.url && event.url !== 'about:blank') {
            this.statusText = '';
            if (!this.isHostWeb) {
              this.currentUrl = event.url;
              this.address = event.url;
            }
          }
        })
        .onErrorReceive(() => {
          this.statusText = '';
          this.errorText = this.isHostWeb ?
            T('the_web_ui_didn_t_open_the_current') :
            T('the_page_failed_to_open_check_the');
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
