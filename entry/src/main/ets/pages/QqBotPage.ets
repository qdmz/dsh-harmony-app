/**
 * QQ 机器人（腾讯官方插件 @tencent-connect/dsh-qqbot）配置页（1.0.6，对齐安卓 1.0.11 / 1.0.12，需消息通道插件 0.2.2+）。
 * 走消息通道插件的 /v1/integrations/qqbot/ 接口，它再调官方插件自己的配置 RPC：
 *   扫码绑定（官方插件申请二维码，手机本地画出，手机 QQ 扫码自动创建并绑定机器人）、
 *   手动填 AppID / AppSecret（只写）、解绑、群聊需 @、流式、访问模式、配对码。保存后官方插件自动热重载。
 * 服务器插件早于 0.2.2：显示升级命令，表单显示但禁用，不再只剩一句提示。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { jObj, jObjs, jStr } from '../common/Companion';
import {
  MC_INSTALL_COMMAND, MC_QQ_MIN_VERSION, MobileChannelsApi, QqStatus, QqView, StateChip, mcErrText, qqBound, qqHeadChip
} from '../common/MobileChannels';
import { FontSize, MONO_FONT, Radius, Space } from '../common/Design';
import { openLinkOrCopy } from '../common/Util';
import { CmdBox, InfoBanner, KindBadge, PageHeader, SectionTitle, StatusChip, Tag } from '../components/Ui';

interface Choice {
  key: string;
  label: string;
}

@Entry
@Component
struct QqBotPage {
  @State loading: boolean = true;
  @State errorText: string = '';
  @State view: QqView | null = null;
  @State busy: boolean = false;
  @State qrError: string = '';
  @State pair: Record<string, Object> | null = null;
  @State showForm: boolean = true;
  @State appId: string = '';
  @State appSecret: string = '';
  @State requireMention: boolean = true;
  @State streaming: boolean = true;
  @State showTools: boolean = false;
  @State handling: string = 'queue';
  @State c2c: string = 'open';
  @State group: string = 'open';
  @State cmd: string = 'open';
  private mc: MobileChannelsApi | null = null;
  private timer: number = -1;
  private cfgLoadedFor: string = '';

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const client: ApiClient | null = await openClient(this.ctx());
    if (!client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    this.mc = new MobileChannelsApi(client);
    await this.load(false);
    // 扫码申请中 / 等待扫码 / 保存中：3 秒轮询一次
    this.timer = setInterval(() => {
      const s: QqStatus | null = this.status();
      if (this.view && this.view.ready && s && s.configurable && ['starting', 'waiting', 'saving'].indexOf(s.bindPhase) >= 0) {
        void this.load(true);
      }
    }, 3000);
  }

  aboutToDisappear(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  async load(silent: boolean): Promise<void> {
    if (!this.mc) {
      return;
    }
    if (!silent) {
      this.loading = true;
      this.errorText = '';
    }
    try {
      const v: QqView = await this.mc.qqView();
      this.view = v;
      const s: QqStatus | null = v.status;
      if (s) {
        if (!silent) {
          this.showForm = !qqBound(s);
        }
        this.applyConfig(s);
      }
    } catch (e) {
      if (!silent) {
        this.errorText = mcErrText(e as Object);
      }
    } finally {
      this.loading = false;
    }
  }

  /** 设置表单从宿主配置取初值（同一份配置只取一次，免得轮询覆盖正在改的值）。 */
  private applyConfig(s: QqStatus): void {
    const cfg: Record<string, Object> | null = s.config;
    if (!cfg) {
      return;
    }
    const sig: string = JSON.stringify(cfg);
    if (sig === this.cfgLoadedFor) {
      return;
    }
    this.cfgLoadedFor = sig;
    const access: Record<string, Object> | null = jObj(cfg, 'access');
    this.requireMention = cfg['requireMention'] !== false;
    this.streaming = cfg['streaming'] !== false;
    this.showTools = cfg['showToolResults'] === true;
    this.handling = jStr(cfg, 'messageHandlingMode') || 'queue';
    this.c2c = jStr(access, 'c2cMode') || 'open';
    this.group = jStr(access, 'groupMode') || 'open';
    this.cmd = jStr(access, 'commandMode') || 'open';
  }

  private status(): QqStatus | null {
    return this.view ? this.view.status : null;
  }

  async act(okMsg: string, work: () => Promise<void>, onError: ((t: string) => void) | null): Promise<void> {
    this.busy = true;
    try {
      await work();
      if (okMsg) {
        promptAction.showToast({ message: okMsg });
      }
    } catch (e) {
      const t: string = mcErrText(e as Object);
      if (onError) {
        onError(t);
      } else {
        promptAction.showToast({ message: t });
      }
    }
    this.busy = false;
    setTimeout(() => {
      void this.load(true);
    }, 1200);
  }

  private refreshQr(): void {
    this.qrError = '';
    void this.act('', async () => {
      if (this.mc) {
        await this.mc.qqRefreshQr();
      }
    }, (t: string) => {
      this.qrError = t;
    });
  }

  private saveCreds(): void {
    const id: string = this.appId.trim();
    const sec: string = this.appSecret.trim();
    this.appSecret = '';
    void this.act('已保存，官方插件正在重载', async () => {
      if (this.mc) {
        await this.mc.qqCredentials(id, sec);
      }
    }, null);
  }

  async unbind(): Promise<void> {
    try {
      const r: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: '解绑 QQ 机器人',
        message: '删除官方插件保存的 AppID / AppSecret，插件重载后回到扫码绑定。',
        buttons: [{ text: '取消', color: '#7A7C8B' }, { text: '解绑', color: '#BA1A1A' }]
      });
      if (r.index !== 1) {
        return;
      }
    } catch (e) {
      return;
    }
    void this.act('已解绑', async () => {
      if (this.mc) {
        await this.mc.qqUnbind();
      }
    }, null);
  }

  private saveSettings(): void {
    const access: Record<string, Object> = { 'c2cMode': this.c2c, 'groupMode': this.group, 'commandMode': this.cmd };
    const patch: Record<string, Object> = {
      'requireMention': this.requireMention, 'streaming': this.streaming, 'showToolResults': this.showTools,
      'messageHandlingMode': this.handling, 'access': access
    };
    void this.act('已保存，官方插件正在重载', async () => {
      if (this.mc) {
        await this.mc.qqConfig(patch);
      }
    }, null);
  }

  private issuePair(purpose: string): void {
    void this.act('', async () => {
      if (this.mc) {
        this.pair = await this.mc.qqPairIssue(purpose);
      }
    }, null);
  }

  private pairCodeText(): string {
    if (!this.pair) {
      return '';
    }
    const list: Record<string, Object>[] = jObjs(this.pair, 'challenges');
    if (list.length > 0) {
      return jStr(list[list.length - 1], 'code');
    }
    return jStr(this.pair, 'code');
  }

  private pairPurposeText(): string {
    if (!this.pair) {
      return '';
    }
    const list: Record<string, Object>[] = jObjs(this.pair, 'challenges');
    return list.length > 0 ? jStr(list[list.length - 1], 'purpose') : jStr(this.pair, 'purpose');
  }

  private headChip(): StateChip {
    const v: QqView | null = this.view;
    if (!v) {
      const c: StateChip = { text: '加载中', tone: 'neutral' };
      return c;
    }
    if (!v.ready) {
      const c: StateChip = { text: '需升级服务器插件', tone: 'bad' };
      return c;
    }
    return v.status ? qqHeadChip(v.status) : qqHeadChip(this.emptyStatus());
  }

  private emptyStatus(): QqStatus {
    const s: QqStatus = {
      state: '', installed: false, loaded: false, version: '', profile: '', hint: '', restartHint: '', installCommands: [],
      installThen: '', docs: '', configurable: false, bindPhase: '', appId: '', qrUrl: '', bindReason: '', connState: '',
      connReason: '', config: null, error: '', setupDocs: 'https://bot.q.qq.com/wiki/', platform: 'https://q.qq.com'
    };
    return s;
  }

  private open(url: string): void {
    openLinkOrCopy(this.ctx(), url);
  }

  private modeChoices(): Choice[] {
    const a: Choice = { key: 'open', label: '所有人' };
    const b: Choice = { key: 'allowlist', label: '白名单' };
    const c: Choice = { key: 'disabled', label: '关闭' };
    return [a, b, c];
  }

  private handlingChoices(): Choice[] {
    const a: Choice = { key: 'queue', label: '排队' };
    const b: Choice = { key: 'interrupt', label: '插话' };
    return [a, b];
  }

  /* ── 构建 ── */

  @Builder
  header() {
    Column() {
      Row() {
        KindBadge({ kind: 'qq', size: 48 })
        Column() {
          Text('QQ 机器人').fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_primary'))
          Row({ space: Space.XS }) {
            StatusChip({ text: this.headChip().text, tone: this.headChip().tone })
            if (this.status() && this.status()!.profile) {
              Tag({ text: 'profile ' + this.status()!.profile })
            }
          }
          .margin({ top: Space.XS })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: Space.M })
        if (this.busy) {
          LoadingProgress().width(24).height(24)
        }
      }
      .width('100%')
      if (this.status() && qqBound(this.status()!) && this.status()!.appId) {
        Text('AppID: ' + this.status()!.appId).fontSize(FontSize.SECTION).fontFamily(MONO_FONT).fontColor($r('app.color.text_primary'))
          .margin({ top: Space.S }).width('100%')
      }
      if (this.status() && this.view && this.view.ready && (this.status()!.connReason || (this.status()!.bindPhase !== 'failed' && this.status()!.bindReason))) {
        Text(this.status()!.connReason ? this.status()!.connReason : this.status()!.bindReason).fontSize(FontSize.SECTION).fontColor($r('app.color.danger'))
          .margin({ top: Space.XS }).width('100%')
      }
      if (this.status() && this.view && !this.view.ready && this.status()!.loaded) {
        Text(`官方 QQ 插件已加载（${this.status()!.version ? this.status()!.version : '?'}），但还没绑定。`).fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary')).margin({ top: Space.S }).width('100%')
      }
    }
    .padding(Space.L)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.XS })
  }

  private credsBound(): boolean {
    const s: QqStatus | null = this.status();
    return this.view !== null && this.view.ready && s !== null && qqBound(s);
  }

  private credsEnabled(): boolean {
    return this.view !== null && this.view.ready;
  }

  @Builder
  credsForm() {
    SectionTitle({ text: this.credsBound() ? '凭据' : '或手动填写 AppID / AppSecret' })
    Column() {
      if (this.credsBound() && !this.showForm) {
        Text('AppSecret 已由官方插件保存（不会回传到手机）。').fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary')).width('100%')
        Row({ space: Space.S }) {
          Button('更换凭据')
            .fontSize(FontSize.SECTION)
            .backgroundColor($r('app.color.accent_surface'))
            .fontColor($r('app.color.accent'))
            .onClick(() => {
              this.showForm = true;
            })
          Button('解绑')
            .fontSize(FontSize.SECTION)
            .enabled(!this.busy)
            .backgroundColor($r('app.color.danger_surface'))
            .fontColor($r('app.color.danger'))
            .onClick(() => {
              void this.unbind();
            })
        }
        .width('100%')
        .margin({ top: Space.S })
      } else {
        Text(this.credsEnabled() ? '在 QQ 开放平台（q.qq.com）创建机器人后，在「开发设置」里复制 AppID 和 AppSecret。AppSecret 只写，保存后不会显示。' :
          '升级服务器插件后可用。')
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
        TextInput({ text: this.appId, placeholder: 'AppID' })
          .type(InputType.Number)
          .enabled(this.credsEnabled())
          .margin({ top: Space.S })
          .onChange((v: string) => {
            this.appId = v.trim();
          })
        TextInput({ text: this.appSecret, placeholder: 'AppSecret' })
          .type(InputType.Password)
          .enabled(this.credsEnabled())
          .margin({ top: Space.XS })
          .onChange((v: string) => {
            this.appSecret = v.trim();
          })
        Row({ space: Space.S }) {
          Button('保存并连接')
            .fontSize(FontSize.ROW)
            .enabled(this.credsEnabled() && !this.busy && this.appId !== '' && this.appSecret !== '')
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .onClick(() => {
              this.saveCreds();
            })
          if (this.credsBound()) {
            Text('取消').fontSize(FontSize.ROW).fontColor($r('app.color.accent')).onClick(() => {
              this.showForm = false;
            })
          }
        }
        .width('100%')
        .margin({ top: Space.S })
      }
    }
    .padding(Space.L)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .margin({ left: Space.PAGE, right: Space.PAGE })
  }

  @Builder
  links() {
    SectionTitle({ text: '帮助' })
    Column() {
      Text('手动方式：登录 QQ 开放平台 q.qq.com → 创建机器人 → 「开发设置」复制 AppID / AppSecret → 在「沙箱配置」里把自己的 QQ 或测试群' +
        '加进去（上线前机器人只能和沙箱成员对话）→ 回到这里保存。')
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_secondary'))
      Row({ space: Space.S }) {
        Button('QQ 开放平台')
          .fontSize(FontSize.SECTION)
          .backgroundColor($r('app.color.accent_surface'))
          .fontColor($r('app.color.accent'))
          .onClick(() => {
            this.open(this.status() ? this.status()!.platform : 'https://q.qq.com');
          })
        Button('机器人文档')
          .fontSize(FontSize.SECTION)
          .backgroundColor($r('app.color.accent_surface'))
          .fontColor($r('app.color.accent'))
          .onClick(() => {
            this.open(this.status() ? this.status()!.setupDocs : 'https://bot.q.qq.com/wiki/');
          })
        Button('官方插件说明')
          .fontSize(FontSize.SECTION)
          .backgroundColor($r('app.color.accent_surface'))
          .fontColor($r('app.color.accent'))
          .onClick(() => {
            this.open(this.status() && this.status()!.docs ? this.status()!.docs : 'https://github.com/tencent-connect/dsh-qqbot');
          })
      }
      .margin({ top: Space.S })
    }
    .alignItems(HorizontalAlign.Start)
    .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, bottom: Space.XXL })
    .width('100%')
  }

  private viewNow(): QqView {
    if (this.view) {
      return this.view;
    }
    const v: QqView = { ready: false, pluginVersion: '', status: null };
    return v;
  }

  private st(): QqStatus {
    const s: QqStatus | null = this.status();
    return s ? s : this.emptyStatus();
  }

  @Builder
  upgradeContent() {
    InfoBanner({
      text: `服务器插件需升级到 ${MC_QQ_MIN_VERSION}+：当前消息通道插件是 ${this.viewNow().pluginVersion ? this.viewNow().pluginVersion : '旧版'}，` +
        '还没有 QQ 扫码绑定和 AppID / AppSecret 填写接口。',
      tone: 'warn'
    })
    SectionTitle({ text: '在 DSH 所在电脑上执行（运行 DSH 的用户）' })
    CmdBox({ cmd: MC_INSTALL_COMMAND })
    Text('脚本会保留已有通道和配置。升级后重启 DSH（移动宿主服务例如 sudo systemctl restart dsh-host），再点右上角刷新。' +
      '移动端插件放在 profile 外（如 /opt/dsh-mobile）时，脚本会读服务的 DSH_MOBILE_PROFILE_NODE_MODULES 装进对应 profile。')
      .fontSize(FontSize.CAPTION)
      .fontColor($r('app.color.text_tertiary'))
      .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.XS })
    if (this.viewNow().status && !this.viewNow().status.installed) {
      SectionTitle({ text: '还需要安装官方 QQ 插件' })
      ForEach(this.viewNow().status.installCommands, (c: string) => {
        CmdBox({ cmd: c })
      }, (c: string) => c)
    }
    SectionTitle({ text: '扫码绑定（推荐）' })
    Column() {
      Text('升级服务器插件后，这里会显示二维码，用手机 QQ 扫码即可创建并绑定机器人。').fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_secondary')).width('100%')
      Button('生成二维码')
        .fontSize(FontSize.ROW)
        .enabled(false)
        .margin({ top: Space.S })
    }
    .alignItems(HorizontalAlign.Start)
    .padding(Space.L)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .margin({ left: Space.PAGE, right: Space.PAGE })
    this.credsForm()
    this.links()
  }

  @Builder
  qrSection() {
    SectionTitle({ text: '扫码绑定（推荐）' })
    Column() {
      if (this.st().bindPhase === 'waiting' && this.st().qrUrl) {
        Text('用手机 QQ 扫码，按提示确认后会自动创建并绑定机器人，凭据由官方插件保存。').fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary')).width('100%')
        Column() {
          QRCode(this.st().qrUrl).width(220).height(220).color(Color.Black).backgroundColor(Color.White)
        }
        .padding(Space.M)
        .backgroundColor(Color.White)
        .borderRadius(Radius.ROW)
        .margin({ top: Space.M, bottom: Space.M })
        Row({ space: Space.S }) {
          Button('换一张')
            .fontSize(FontSize.SECTION)
            .enabled(!this.busy)
            .backgroundColor($r('app.color.accent_surface'))
            .fontColor($r('app.color.accent'))
            .onClick(() => {
              this.refreshQr();
            })
          Button('用 QQ 打开')
            .fontSize(FontSize.SECTION)
            .backgroundColor($r('app.color.accent_surface'))
            .fontColor($r('app.color.accent'))
            .onClick(() => {
              this.open(this.st().qrUrl);
            })
        }
      } else if (this.st().bindPhase === 'saving') {
        Row({ space: Space.S }) {
          LoadingProgress().width(20).height(20)
          Text('已扫码，正在保存凭据…').fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
      } else if (this.st().bindPhase === 'failed') {
        Text('扫码流程失败：' + (this.st().bindReason ? this.st().bindReason : '未知原因')).fontSize(FontSize.SECTION)
          .fontColor($r('app.color.danger')).width('100%')
        Button('重新生成二维码')
          .fontSize(FontSize.ROW)
          .enabled(!this.busy)
          .backgroundColor($r('app.color.accent'))
          .fontColor($r('app.color.text_on_accent'))
          .margin({ top: Space.S })
          .onClick(() => {
            this.refreshQr();
          })
      } else if (this.st().bindPhase === 'starting') {
        Row({ space: Space.S }) {
          LoadingProgress().width(20).height(20)
          Text('正在向 QQ 申请二维码…').fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary')).layoutWeight(1)
          Text('重新生成').fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).onClick(() => {
            this.refreshQr();
          })
        }
        .width('100%')
      } else {
        Text('点下面的按钮，由官方插件向 QQ 申请绑定二维码，手机 QQ 扫码确认即可创建并绑定机器人。').fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary')).width('100%')
        Button('生成二维码')
          .fontSize(FontSize.ROW)
          .enabled(!this.busy)
          .backgroundColor($r('app.color.accent'))
          .fontColor($r('app.color.text_on_accent'))
          .margin({ top: Space.S })
          .onClick(() => {
            this.refreshQr();
          })
      }
      if (this.qrError) {
        Text('生成二维码失败：' + this.qrError).fontSize(FontSize.SECTION).fontColor($r('app.color.danger'))
          .margin({ top: Space.S }).width('100%')
        Button('重试')
          .fontSize(FontSize.SECTION)
          .enabled(!this.busy)
          .backgroundColor($r('app.color.danger_surface'))
          .fontColor($r('app.color.danger'))
          .margin({ top: Space.XS })
          .onClick(() => {
            this.refreshQr();
          })
      }
    }
    .alignItems(HorizontalAlign.Center)
    .padding(Space.L)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .margin({ left: Space.PAGE, right: Space.PAGE })
  }

  @Builder
  choiceRow(label: string, value: string, options: Choice[], onPick: (k: string) => void) {
    Text(label).fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary')).margin({ top: Space.M }).width('100%')
    Row({ space: Space.XS }) {
      ForEach(options, (o: Choice) => {
        Text(o.label)
          .fontSize(FontSize.SECTION)
          .padding({ left: Space.M, right: Space.M, top: 5, bottom: 5 })
          .borderRadius(Radius.CHIP)
          .fontColor(value === o.key ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
          .backgroundColor(value === o.key ? $r('app.color.accent') : $r('app.color.field'))
          .onClick(() => {
            onPick(o.key);
          })
      }, (o: Choice) => o.key + (value === o.key))
    }
    .width('100%')
    .margin({ top: Space.XS })
  }

  @Builder
  switchRow(label: string, on: boolean, onSet: (v: boolean) => void) {
    Row() {
      Text(label).fontSize(FontSize.ROW).fontColor($r('app.color.text_primary')).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: on })
        .selectedColor($r('app.color.accent'))
        .onChange((v: boolean) => {
          onSet(v);
        })
    }
    .width('100%')
    .height(44)
  }

  @Builder
  settings() {
    SectionTitle({ text: '设置' })
    Column() {
      this.switchRow('群聊需要 @机器人', this.requireMention, (v: boolean) => {
        this.requireMention = v;
      })
      this.switchRow('私聊流式输出', this.streaming, (v: boolean) => {
        this.streaming = v;
      })
      this.switchRow('显示工具调用结果', this.showTools, (v: boolean) => {
        this.showTools = v;
      })
      this.choiceRow('忙时新消息', this.handling, this.handlingChoices(), (k: string) => {
        this.handling = k;
      })
      this.choiceRow('私聊', this.c2c, this.modeChoices(), (k: string) => {
        this.c2c = k;
      })
      this.choiceRow('群聊', this.group, this.modeChoices(), (k: string) => {
        this.group = k;
      })
      this.choiceRow('斜杠命令', this.cmd, this.modeChoices(), (k: string) => {
        this.cmd = k;
      })
      Button('保存设置')
        .fontSize(FontSize.ROW)
        .enabled(!this.busy)
        .backgroundColor($r('app.color.accent'))
        .fontColor($r('app.color.text_on_accent'))
        .margin({ top: Space.M })
        .onClick(() => {
          this.saveSettings();
        })
      Text('保存后官方插件自动重载，进行中的机器人会话会重置。').fontSize(FontSize.CAPTION)
        .fontColor($r('app.color.text_tertiary')).margin({ top: Space.XS }).width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .padding(Space.L)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .margin({ left: Space.PAGE, right: Space.PAGE })
  }

  @Builder
  pairCard() {
    SectionTitle({ text: '配对码' })
    Column() {
      Text('生成一个配对码，在 QQ 里发给机器人，就能把对方加为主人或白名单成员。').fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_secondary')).width('100%')
      Row({ space: Space.S }) {
        Button('主人').fontSize(FontSize.SECTION).enabled(!this.busy).backgroundColor($r('app.color.accent_surface'))
          .fontColor($r('app.color.accent')).onClick(() => {
            this.issuePair('owner');
          })
        Button('私聊').fontSize(FontSize.SECTION).enabled(!this.busy).backgroundColor($r('app.color.accent_surface'))
          .fontColor($r('app.color.accent')).onClick(() => {
            this.issuePair('allow-c2c');
          })
        Button('群').fontSize(FontSize.SECTION).enabled(!this.busy).backgroundColor($r('app.color.accent_surface'))
          .fontColor($r('app.color.accent')).onClick(() => {
            this.issuePair('allow-group');
          })
      }
      .margin({ top: Space.S })
      if (this.pairCodeText()) {
        Text(this.pairCodeText()).fontSize(26).fontFamily(MONO_FONT).fontColor($r('app.color.text_primary'))
          .margin({ top: Space.M })
        Text(this.pairPurposeText()).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
      }
    }
    .alignItems(HorizontalAlign.Start)
    .padding(Space.L)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .margin({ left: Space.PAGE, right: Space.PAGE })
  }

  @Builder
  readyContent() {
    if (!this.st().loaded) {
      InfoBanner({ text: this.st().restartHint ? this.st().restartHint : (this.st().hint ? this.st().hint : '官方 QQ 插件当前不可配置'), tone: 'warn' })
      if (!this.st().installed || this.st().state === 'installed-not-loaded') {
        SectionTitle({ text: '在 DSH 所在电脑上执行' })
        ForEach(this.st().installCommands, (c: string) => {
          CmdBox({ cmd: c })
        }, (c: string) => c)
        if (this.st().installThen) {
          Text(this.st().installThen).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
            .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.XS })
        }
      }
      this.links()
    } else {
      if (!this.st().configurable) {
        InfoBanner({
          text: '官方插件的配置接口暂时不可用：' + (this.st().error ? this.st().error : '未知原因'), tone: 'error', actionText: '重试',
          onAction: () => {
            void this.load(false);
          }
        })
      }
      if (!qqBound(this.st())) {
        this.qrSection()
      }
      this.credsForm()
      if (qqBound(this.st())) {
        if (this.st().config) {
          this.settings()
        }
        this.pairCard()
      }
      this.links()
    }
  }

  build() {
    Column() {
      PageHeader({
        title: 'QQ 机器人',
        subtitle: '腾讯官方插件' + (this.status() && this.status()!.version ? ' · ' + this.status()!.version : ''),
        actionText: '刷新',
        onBack: () => {
          router.back();
        },
        onAction: () => {
          void this.load(false);
        }
      })
      if (this.loading && !this.view) {
        Column() {
          LoadingProgress().width(36).height(36)
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (!this.view) {
        Column() {
          InfoBanner({ text: this.errorText ? this.errorText : '加载失败', tone: 'error', actionText: '重试', onAction: () => {
            void this.load(false);
          } })
        }
        .layoutWeight(1)
      } else {
        Scroll() {
          Column() {
            this.header()
            if (!this.view.ready) {
              this.upgradeContent()
            } else if (this.view.status) {
              this.readyContent()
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
  }
}
