/**
 * 终端（方式 A，经 DSH 通道；1.0.6，对齐安卓 1.0.7）：扩展包 --terminal 模块在宿主 127.0.0.1:8933 起 PTY 服务，
 * App 先向 8932 要票据，再在手机本机开回环代理（LocalPipeProxy）经加密预览管道连 8933，
 * xterm.js 在 ArkWeb 里渲染（页面由扩展包提供）。多标签：每个标签一个服务器端会话（断线 10 分钟内重连会回放输出）。
 * 页面通过 javaScriptProxy「DshTerm」回传连接状态、修饰键和选中文本（复制）。不开 SSH 端口。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import pasteboard from '@ohos.pasteboard';
import promptAction from '@ohos.promptAction';
import { webview } from '@kit.ArkWeb';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import {
  CompanionConn, TERM_PORT, companionInstallCommand, connectCompanion, jNum, jStr
} from '../common/Companion';
import { HostSession } from '../common/Models';
import { LocalPipeProxy } from '../common/PreviewPipe';
import { loadHostSession } from '../common/Store';
import { FontSize, Radius, Space } from '../common/Design';
import { copyText } from '../common/Util';
import { CompanionGate, companionDeviceName } from '../components/CompanionGate';
import { CmdBox, InfoBanner, PageHeader } from '../components/Ui';
import { T } from '../common/I18n';
import { NavDrawerOverlay } from '../components/NavDrawer';

interface TermTab {
  sid: string;
  title: string;
}

interface KeyDef {
  label: string;
  seq: string;
}

/** 注入给终端页的桥（页面里 window.DshTerm）。 */
class TermBridge {
  private onStateCb: (s: string, d: string) => void;

  constructor(onState: (s: string, d: string) => void) {
    this.onStateCb = onState;
  }

  onState(s: string, d: string): void {
    this.onStateCb(s, d);
  }

  copy(text: string): void {
    if (text) {
      copyText(text, T('copied'));
    }
  }
}

@Entry
@Component
struct TerminalPage {
  @State showDrawer: boolean = false;
  @State phase: string = 'connecting';
  @State gateError: string = '';
  @State termInstalled: boolean = true;
  @State err: string = '';
  @State ready: boolean = false;
  @State tabs: TermTab[] = [];
  @State current: number = 0;
  @State termState: string = '';
  @State mods: string = 'none';
  private api: ApiClient | null = null;
  private conn: CompanionConn | null = null;
  private instanceId: string = '';
  private proxy: LocalPipeProxy | null = null;
  private ticket: string = '';
  private controllers: Map<string, webview.WebviewController> = new Map<string, webview.WebviewController>();
  private bridge: TermBridge = new TermBridge((s: string, d: string) => {
    if (s === 'mods') {
      this.mods = d;
    } else {
      this.termState = s;
    }
  });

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
    this.phase = 'connecting';
    this.err = '';
    const c: CompanionConn = await connectCompanion(this.api, this.instanceId, companionDeviceName());
    this.conn = c;
    this.gateError = c.error;
    this.termInstalled = c.status ? c.status.terminalInstalled : false;
    this.phase = c.phase;
    if (c.phase === 'ready' && this.termInstalled) {
      await this.openTerminal();
    }
  }

  async openTerminal(): Promise<void> {
    if (!this.conn || !this.conn.client || !this.api) {
      return;
    }
    try {
      const t: Record<string, Object> = await this.conn.client.terminalTicket();
      this.ticket = jStr(t, 'ticket');
      if (this.proxy) {
        await this.proxy.stop();
      }
      const p: LocalPipeProxy = new LocalPipeProxy(this.api, jNum(t, 'port', TERM_PORT));
      await p.start();
      this.proxy = p;
      if (this.tabs.length === 0) {
        this.addTab();
      }
      this.ready = true;
    } catch (e) {
      this.err = (e as Error).message;
    }
  }

  private addTab(): void {
    const sid: string = 't' + Date.now().toString(36);
    this.controllers.set(sid, new webview.WebviewController());
    const t: TermTab = { sid: sid, title: String(this.tabs.length + 1) };
    this.tabs = this.tabs.concat([t]);
    this.current = this.tabs.length - 1;
  }

  private closeTab(i: number): void {
    const t: TermTab = this.tabs[i];
    this.js('try{window.dshKill&&window.dshKill()}catch(e){}', t.sid);
    this.tabs = this.tabs.filter((x: TermTab) => x.sid !== t.sid);
    setTimeout(() => {
      this.controllers.delete(t.sid);
    }, 500);
    if (this.current >= this.tabs.length) {
      this.current = Math.max(0, this.tabs.length - 1);
    }
  }

  private controllerOf(sid: string): webview.WebviewController {
    let c: webview.WebviewController | undefined = this.controllers.get(sid);
    if (!c) {
      c = new webview.WebviewController();
      this.controllers.set(sid, c);
    }
    return c;
  }

  private isCurrent(sid: string): boolean {
    return this.current < this.tabs.length && this.tabs[this.current].sid === sid;
  }

  private urlOf(sid: string): string {
    return this.proxy ? this.proxy.url(`/term/?t=${encodeURIComponent(this.ticket)}&s=${sid}`) : 'about:blank';
  }

  private js(code: string, sid: string): void {
    const target: string = sid ? sid : (this.tabs.length > this.current ? this.tabs[this.current].sid : '');
    const c: webview.WebviewController | undefined = this.controllers.get(target);
    if (!c) {
      return;
    }
    try {
      c.runJavaScript(code).catch(() => {
        // 页面未就绪
      });
    } catch (e) {
      // 页面未就绪
    }
  }

  private send(seq: string): void {
    this.js(`window.dshSend(${JSON.stringify(seq)})`, '');
  }

  private keys(): KeyDef[] {
    const list: string[][] = [['Esc', '\u001b'], ['Tab', '\t'], ['↑', '\u001b[A'], ['↓', '\u001b[B'], ['←', '\u001b[D'],
      ['→', '\u001b[C'], ['|', '|'], ['/', '/'], ['~', '~'], ['-', '-'], ['Home', '\u001b[H'], ['End', '\u001b[F'],
      ['PgUp', '\u001b[5~'], ['PgDn', '\u001b[6~'], ['^C', '\u0003'], ['^D', '\u0004'], ['^L', '\u000c']];
    return list.map((p: string[]) => {
      const k: KeyDef = { label: p[0], seq: p[1] };
      return k;
    });
  }

  private subtitle(): string {
    if (this.termState === 'open') {
      return T('connected_host_shell');
    }
    if (this.termState === 'closed') {
      return T('disconnected_reconnecting');
    }
    if (this.termState === 'connecting') {
      return T('connecting_2');
    }
    if (this.termState === 'exit') {
      return T('session_ended');
    }
    return T('over_the_dsh_encrypted_channel_no');
  }

  private pasteFromClipboard(): void {
    try {
      pasteboard.getSystemPasteboard().getData().then((data: pasteboard.PasteData) => {
        const text: string = data.getPrimaryText();
        if (text) {
          this.js(`window.dshPaste(${JSON.stringify(text)})`, '');
        }
      }).catch(() => {
        promptAction.showToast({ message: T('couldn_t_read_the_clipboard') });
      });
    } catch (e) {
      promptAction.showToast({ message: T('couldn_t_read_the_clipboard') });
    }
  }

  @Builder
  keyBar() {
    Scroll() {
      Row({ space: Space.XS }) {
        Text('Ctrl')
          .fontSize(FontSize.COMPACT)
          .padding({ left: Space.S, right: Space.S, top: 6, bottom: 6 })
          .borderRadius(Radius.COMPACT)
          .fontColor(this.mods.indexOf('ctrl') >= 0 ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
          .backgroundColor(this.mods.indexOf('ctrl') >= 0 ? $r('app.color.accent') : $r('app.color.field'))
          .onClick(() => {
            this.js("window.dshMod('ctrl')", '');
          })
        Text('Alt')
          .fontSize(FontSize.COMPACT)
          .padding({ left: Space.S, right: Space.S, top: 6, bottom: 6 })
          .borderRadius(Radius.COMPACT)
          .fontColor(this.mods.indexOf('alt') >= 0 ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
          .backgroundColor(this.mods.indexOf('alt') >= 0 ? $r('app.color.accent') : $r('app.color.field'))
          .onClick(() => {
            this.js("window.dshMod('alt')", '');
          })
        ForEach(this.keys(), (k: KeyDef) => {
          Text(k.label)
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_primary'))
            .padding({ left: Space.S, right: Space.S, top: 6, bottom: 6 })
            .onClick(() => {
              this.send(k.seq);
            })
        }, (k: KeyDef) => k.label)
        Text(T('copy'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding({ left: Space.S, right: Space.S, top: 6, bottom: 6 })
          .onClick(() => {
            this.js('window.dshCopy()', '');
          })
        PasteButton({ icon: PasteIconStyle.LINES, text: PasteDescription.PASTE, buttonType: ButtonType.Capsule })
          .fontSize(FontSize.COMPACT)
          .onClick((event: ClickEvent, result: PasteButtonOnClickResult) => {
            if (result === PasteButtonOnClickResult.SUCCESS) {
              this.pasteFromClipboard();
            }
          })
      }
      .padding({ left: Space.S, right: Space.S, top: Space.XS, bottom: Space.XS })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .backgroundColor($r('app.color.surface'))
  }

  build() {
    Stack() {
    Column() {
      PageHeader({
        showMenu: true, onMenu: () => { this.showDrawer = true; },
        title: T('terminal'), subtitle: this.subtitle(), actionText: this.ready ? T('reconnect') : T('refresh'),
        onBack: () => {
          router.back();
        },
        onAction: () => {
          if (this.ready) {
            this.js('window.dshReconnect()', '');
          } else {
            void this.connect();
          }
        }
      })
      if (this.phase !== 'ready') {
        Column() {
          CompanionGate({
            phase: this.phase, error: this.gateError, feature: T('terminal'), modules: ['terminal'],
            onRetry: () => {
              void this.connect();
            }
          })
        }
        .layoutWeight(1)
      } else if (!this.termInstalled) {
        Column() {
          InfoBanner({
            text: T('the_extension_is_installed_but_has'),
            tone: 'info'
          })
          CmdBox({ cmd: companionInstallCommand(['credentials', 'connectors', 'terminal'], false, true) })
          InfoBanner({ text: T('direct_ssh_from_the_phone_option_b'), tone: 'info' })
        }
        .layoutWeight(1)
      } else {
        if (this.err) {
          InfoBanner({ text: T('terminal_connection_failed') + this.err, tone: 'error', actionText: T('retry'), onAction: () => {
            void this.openTerminal();
          } })
        }
        Row() {
          Scroll() {
            Row({ space: Space.XS }) {
              ForEach(this.tabs, (t: TermTab, i: number) => {
                Row({ space: Space.XS }) {
                  Text(T('session_2') + t.title)
                    .fontSize(FontSize.COMPACT)
                    .fontColor(i === this.current ? $r('app.color.accent') : $r('app.color.text_secondary'))
                  if (this.tabs.length > 1) {
                    Text('×').fontSize(FontSize.ROW).fontColor($r('app.color.text_tertiary')).onClick(() => {
                      this.closeTab(i);
                    })
                  }
                }
                .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                .borderRadius(Radius.CHIP)
                .backgroundColor(i === this.current ? $r('app.color.accent_surface') : Color.Transparent)
                .onClick(() => {
                  this.current = i;
                })
              }, (t: TermTab, i: number) => t.sid + (i === this.current) + this.tabs.length)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .layoutWeight(1)
          Text('＋').fontSize(FontSize.H3).fontColor($r('app.color.accent')).padding({ left: Space.M, right: Space.M })
            .enabled(this.ready)
            .onClick(() => {
              this.addTab();
            })
          Text('A-').fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary')).padding({ left: Space.S, right: Space.S })
            .onClick(() => {
              this.js('window.dshFont(-1)', '');
            })
          Text('A+').fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary')).padding({ left: Space.S, right: Space.M })
            .onClick(() => {
              this.js('window.dshFont(1)', '');
            })
        }
        .width('100%')
        .padding({ left: Space.S, top: Space.XS, bottom: Space.XS })
        Stack() {
          if (!this.ready) {
            if (!this.err) {
              LoadingProgress().width(36).height(36)
            }
          } else {
            ForEach(this.tabs, (t: TermTab) => {
              Web({ src: this.urlOf(t.sid), controller: this.controllerOf(t.sid) })
                .javaScriptAccess(true)
                .domStorageAccess(true)
                .javaScriptProxy({
                  object: this.bridge,
                  name: 'DshTerm',
                  methodList: ['onState', 'copy'],
                  controller: this.controllerOf(t.sid)
                })
                .width('100%')
                .height('100%')
                .visibility(this.isCurrent(t.sid) ? Visibility.Visible : Visibility.Hidden)
            }, (t: TermTab) => t.sid)
          }
        }
        .layoutWeight(1)
        .width('100%')
        .backgroundColor('#111218')
        this.keyBar()
      }
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
      NavDrawerOverlay({ current: 'pages/TerminalPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
