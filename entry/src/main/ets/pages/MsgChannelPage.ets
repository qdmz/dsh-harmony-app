/**
 * 消息通道详情（1.0.6，对齐安卓 MsgChannelScreen）：状态与计数、扫码绑定（二维码在手机本地画出，
 * 微信需要时输入 PIN）、配置表单（凭据只写）、谁可以对话 + 配对码、会话、测试推送、最近日志、删除。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { jNum, jObj, jStr, jStrs } from '../common/Companion';
import {
  ChannelField, ChannelKind, ChannelLog, ChannelLogin, ChannelsInfo, ChannelsProbe, ChannelSummary, MobileChannelsApi,
  StateChip, channelStateChip, fieldsForKind, infoKind, kindCap, kindExternal, kindLabel, kindSupportsCredentials,
  kindSupportsQr, loginTerminal, maturityLabel, mcErrText, normalizeKind, parseChannel, targetKeys
} from '../common/MobileChannels';
import { FontSize, MONO_FONT, Radius, Space } from '../common/Design';
import { copyText, formatTime } from '../common/Util';
import { EmptyState, InfoBanner, KindBadge, PageHeader, SectionTitle, StatusChip, Tag } from '../components/Ui';

interface DetailParams {
  id?: string;
  title?: string;
}

interface ExtraKV {
  uid: number;
  key: string;
  value: string;
  secret: boolean;
}

interface ModeItem {
  mode: string;
  label: string;
}

@Entry
@Component
struct MsgChannelPage {
  @State id: string = '';
  @State title: string = '';
  @State loading: boolean = true;
  @State errorText: string = '';
  @State summary: ChannelSummary | null = null;
  @State kind: ChannelKind | null = null;
  @State config: Record<string, Object> = {};
  @State hasSecrets: string[] = [];
  @State sessions: Record<string, Object>[] = [];
  @State logs: ChannelLog[] = [];
  @State access: Record<string, Object> | null = null;
  @State login: ChannelLogin | null = null;
  @State pin: string = '';
  @State pairCode: Record<string, Object> | null = null;
  @State busy: boolean = false;
  @State label: string = '';
  @State values: Record<string, string> = {};
  @State secrets: Record<string, string> = {};
  @State extras: ExtraKV[] = [];
  @State testKey: string = '';
  @State testTarget: string = '';
  @State testText: string = '来自 DSH 鸿蒙客户端的测试消息';
  private mc: MobileChannelsApi | null = null;
  private infoCache: ChannelsInfo | null = null;
  private pollTimer: number = -1;
  private extraSeq: number = 0;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const p = router.getParams() as DetailParams;
    this.id = p && p.id ? p.id : '';
    this.title = p && p.title ? p.title : this.id;
    const client: ApiClient | null = await openClient(this.ctx());
    if (!client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    this.mc = new MobileChannelsApi(client);
    try {
      const probe: ChannelsProbe = await this.mc.probe();
      this.infoCache = probe.info;
    } catch (e) {
      this.infoCache = null;
    }
    await this.load(false);
  }

  aboutToDisappear(): void {
    this.stopPoll();
    if (this.mc && this.login && !loginTerminal(this.login)) {
      void this.mc.loginCancel(this.id).catch(() => {
      });
    }
  }

  async load(silent: boolean): Promise<void> {
    if (!this.mc || !this.id) {
      return;
    }
    if (!silent) {
      this.loading = true;
      this.errorText = '';
    }
    try {
      const j: Record<string, Object> = await this.mc.channel(this.id);
      const chObj: Record<string, Object> | null = jObj(j, 'channel');
      const s: ChannelSummary = parseChannel(chObj ? chObj : {});
      this.summary = s;
      this.kind = this.infoCache ? infoKind(this.infoCache, s.kind) : null;
      const cfg: Record<string, Object> | null = jObj(j, 'config');
      this.config = cfg ? cfg : {};
      this.hasSecrets = jStrs(j, 'hasSecrets');
      if (!silent || !this.label) {
        this.label = s.label;
        const v: Record<string, string> = {};
        for (const f of this.fields()) {
          if (!f.secret) {
            v[f.key] = jStr(this.config, f.key);
          }
        }
        this.values = v;
      }
      if (!this.testKey) {
        this.testKey = targetKeys(s.kind)[0];
      }
      try {
        this.sessions = await this.mc.sessions(this.id);
      } catch (e) {
        this.sessions = [];
      }
      try {
        this.logs = (await this.mc.logs(this.id, 30)).slice(0, 30);
      } catch (e) {
        this.logs = [];
      }
      try {
        this.access = await this.mc.access(this.id);
      } catch (e) {
        this.access = null;
      }
    } catch (e) {
      this.errorText = mcErrText(e as Object);
    } finally {
      this.loading = false;
    }
  }

  private fields(): ChannelField[] {
    return this.summary ? fieldsForKind(this.kind, this.summary.kind) : [];
  }

  private isWx(): boolean {
    return this.summary !== null && normalizeKind(this.summary.kind) === 'wechat';
  }

  private qrCapable(): boolean {
    if (!this.summary) {
      return false;
    }
    if (this.kind) {
      return kindSupportsQr(this.kind);
    }
    return ['wechat', 'wecom', 'feishu'].indexOf(normalizeKind(this.summary.kind)) >= 0;
  }

  private showConfig(): boolean {
    if (this.kind && kindExternal(this.kind)) {
      return false;
    }
    return this.fields().length > 0 || !this.kind || kindSupportsCredentials(this.kind);
  }

  /** 与安卓一致：类型声明了 proactive 能力（或宿主没给类型信息）且不是官方插件时才给测试推送。 */
  private showTest(): boolean {
    if (!this.kind) {
      return true;
    }
    return !kindExternal(this.kind) && kindCap(this.kind, 'proactive');
  }

  private stopPoll(): void {
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private startPoll(): void {
    this.stopPoll();
    this.pollTimer = setInterval(() => {
      void this.pollLogin();
    }, 2000);
  }

  async pollLogin(): Promise<void> {
    if (!this.mc || !this.login || loginTerminal(this.login)) {
      this.stopPoll();
      return;
    }
    try {
      const l: ChannelLogin | null = await this.mc.loginPoll(this.id);
      if (l) {
        this.login = l;
        if (l.state === 'confirmed') {
          await this.load(true);
        }
        if (loginTerminal(l)) {
          this.stopPoll();
        }
      }
    } catch (e) {
      // 下一轮再试
    }
  }

  async startQr(): Promise<void> {
    if (!this.mc) {
      return;
    }
    try {
      this.login = await this.mc.loginStart(this.id);
      this.pin = '';
      if (this.login && !loginTerminal(this.login)) {
        this.startPoll();
      }
    } catch (e) {
      promptAction.showToast({ message: mcErrText(e as Object) });
    }
  }

  async cancelQr(): Promise<void> {
    this.stopPoll();
    if (this.mc) {
      try {
        await this.mc.loginCancel(this.id);
      } catch (e) {
        // 忽略
      }
    }
    this.login = null;
  }

  async submitPin(): Promise<void> {
    if (!this.mc) {
      return;
    }
    try {
      const l: ChannelLogin | null = await this.mc.loginPin(this.id, this.pin);
      if (l) {
        this.login = l;
      }
    } catch (e) {
      promptAction.showToast({ message: mcErrText(e as Object) });
    }
  }

  async toggle(on: boolean): Promise<void> {
    if (!this.mc) {
      return;
    }
    this.busy = true;
    try {
      await this.mc.setEnabled(this.id, on);
      await this.load(true);
    } catch (e) {
      promptAction.showToast({ message: mcErrText(e as Object) });
    }
    this.busy = false;
  }

  async save(): Promise<void> {
    if (!this.mc || !this.summary) {
      return;
    }
    const cfg: Record<string, string> = {};
    const sec: Record<string, string> = {};
    for (const f of this.fields()) {
      if (f.secret) {
        const v: string | undefined = this.secrets[f.key];
        if (v !== undefined && v.trim()) {
          sec[f.key] = v.trim();
        }
      } else {
        const v: string = this.values[f.key] !== undefined ? this.values[f.key] : '';
        if (v !== jStr(this.config, f.key)) {
          cfg[f.key] = v;
        }
      }
    }
    for (const x of this.extras) {
      if (x.key.trim() && x.value.trim()) {
        if (x.secret) {
          sec[x.key.trim()] = x.value;
        } else {
          cfg[x.key.trim()] = x.value;
        }
      }
    }
    const newLabel: string | null = this.label.trim() && this.label !== this.summary.label ? this.label.trim() : null;
    this.busy = true;
    try {
      await this.mc.update(this.id, newLabel, cfg, sec);
      promptAction.showToast({ message: '已保存，通道会自动重连' });
      this.secrets = {};
      this.extras = [];
      await this.load(true);
    } catch (e) {
      promptAction.showToast({ message: mcErrText(e as Object) });
    }
    this.busy = false;
  }

  async setMode(mode: string): Promise<void> {
    if (!this.mc) {
      return;
    }
    const body: Record<string, Object> = {};
    if (this.access) {
      for (const k of Object.keys(this.access)) {
        if (k !== 'ok') {
          body[k] = this.access[k];
        }
      }
    }
    body['mode'] = mode;
    try {
      await this.mc.setAccess(this.id, body);
      await this.load(true);
    } catch (e) {
      promptAction.showToast({ message: mcErrText(e as Object) });
    }
  }

  async newPairCode(): Promise<void> {
    if (!this.mc) {
      return;
    }
    try {
      this.pairCode = await this.mc.pairCode(this.id);
    } catch (e) {
      promptAction.showToast({ message: mcErrText(e as Object) });
    }
  }

  async sendTest(): Promise<void> {
    if (!this.mc) {
      return;
    }
    try {
      await this.mc.test(this.id, this.testKey, this.testTarget, this.testText);
      promptAction.showToast({ message: '已发送' });
    } catch (e) {
      promptAction.showToast({ message: mcErrText(e as Object) });
    }
  }

  async confirmDelete(): Promise<void> {
    if (!this.mc) {
      return;
    }
    try {
      const r: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: '删除通道',
        message: '同时删除它的凭据与会话映射（DSH 里的会话本身保留）。',
        buttons: [{ text: '取消', color: '#7A7C8B' }, { text: '删除', color: '#BA1A1A' }]
      });
      if (r.index !== 1) {
        return;
      }
      await this.mc.remove(this.id);
      promptAction.showToast({ message: '已删除' });
      router.back();
    } catch (e) {
      if (e instanceof Error) {
        promptAction.showToast({ message: mcErrText(e as Object) });
      }
    }
  }

  private setValue(k: string, v: string): void {
    const n: Record<string, string> = {};
    for (const key of Object.keys(this.values)) {
      n[key] = this.values[key];
    }
    n[k] = v;
    this.values = n;
  }

  private setSecret(k: string, v: string): void {
    const n: Record<string, string> = {};
    for (const key of Object.keys(this.secrets)) {
      n[key] = this.secrets[key];
    }
    n[k] = v;
    this.secrets = n;
  }

  private fieldValue(k: string, f: ChannelField): string {
    const v: string | undefined = this.values[k];
    if (v !== undefined && v !== '') {
      return v;
    }
    return f.options.length > 0 ? f.options[0] : '';
  }

  private addExtra(secret: boolean): void {
    this.extraSeq++;
    const x: ExtraKV = { uid: this.extraSeq, key: '', value: '', secret: secret };
    this.extras = this.extras.concat([x]);
  }

  private updateExtra(uid: number, key: string | null, value: string | null): void {
    this.extras = this.extras.map((x: ExtraKV) => {
      if (x.uid !== uid) {
        return x;
      }
      const y: ExtraKV = { uid: x.uid, key: key !== null ? key : x.key, value: value !== null ? value : x.value, secret: x.secret };
      return y;
    });
  }

  private loginStateText(s: string): string {
    const map: Record<string, string> = {
      'waiting': '等待扫码', 'scanned': '已扫码，请在手机上确认', 'needs_pin': '请输入手机上显示的数字',
      'pin_submitted': '已提交，等待确认', 'confirmed': '绑定成功', 'expired': '二维码已过期',
      'already_bound': '该微信已绑定在别的宿主', 'error': '出错'
    };
    const v: string | undefined = map[s];
    return v !== undefined ? v : s;
  }

  private loginTone(s: string): string {
    if (s === 'confirmed') {
      return 'ok';
    }
    if (s === 'expired' || s === 'already_bound' || s === 'error') {
      return 'bad';
    }
    return 'neutral';
  }

  private showQrImage(): boolean {
    return this.login !== null && this.login.qrContent !== '' &&
      ['waiting', 'scanned', 'needs_pin', 'pin_submitted'].indexOf(this.login.state) >= 0;
  }

  private currentMode(): string {
    const m: string = jStr(this.access, 'mode');
    return m ? m : (this.summary ? this.summary.accessMode : '');
  }

  private modes(): ModeItem[] {
    const a: ModeItem = { mode: 'pairing', label: '配对码' };
    const b: ModeItem = { mode: 'allowlist', label: '白名单' };
    const c: ModeItem = { mode: 'open', label: '所有人' };
    const d: ModeItem = { mode: 'disabled', label: '关闭' };
    return [a, b, c, d];
  }

  private extrasLine(): string {
    if (!this.summary) {
      return '';
    }
    const st: Record<string, Object> | null = jObj(this.summary.raw, 'status');
    const parts: string[] = [];
    if (jStr(st, 'username')) {
      parts.push('@' + jStr(st, 'username'));
    }
    if (jStr(st, 'botId')) {
      parts.push('bot ' + jStr(st, 'botId'));
    }
    if (st && st['privacyMode'] === true) {
      parts.push('隐私模式：群里只收 @ / 命令 / 回复');
    }
    if (jStr(st, 'proxy')) {
      parts.push('代理 ' + jStr(st, 'proxy'));
    }
    return parts.join(' · ');
  }

  private targetHint(key: string): string {
    if (this.isWx()) {
      return '留空 = 主人';
    }
    const k: string = this.summary ? normalizeKind(this.summary.kind) : '';
    if (k === 'telegram' && key === 'chatId') {
      return '私聊 = 用户数字 id，群为负数';
    }
    if (k === 'dingtalk' && key === 'userId') {
      return '员工 userId（单聊）';
    }
    if (k === 'dingtalk' && key === 'chatId') {
      return '群 openConversationId（cid…）';
    }
    return key;
  }

  private chip(): StateChip {
    return channelStateChip(this.summary ? this.summary.state : '');
  }

  /* ── 构建 ── */

  @Builder
  stat(label: string, value: string) {
    Column() {
      Text(value).fontSize(FontSize.H3).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_primary'))
      Text(label).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
    }
    .layoutWeight(1)
  }

  /** 构建期取当前通道（@Builder 按值传参不会随状态刷新，所以一律读 this）。 */
  private cur(): ChannelSummary {
    return this.summary ? this.summary : parseChannel({});
  }

  @Builder
  headCard() {
    Column() {
      Row() {
        KindBadge({ kind: this.cur().kind, size: 48 })
        Column() {
          Text(this.cur().label).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_primary'))
          Row({ space: Space.XS }) {
            StatusChip({ text: this.chip().text, tone: this.chip().tone })
            if (this.kind && maturityLabel(this.kind.maturity)) {
              Tag({ text: maturityLabel(this.kind.maturity) })
            }
          }
          .margin({ top: Space.XS })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: Space.M })
        if (this.busy) {
          LoadingProgress().width(24).height(24)
        } else {
          Toggle({ type: ToggleType.Switch, isOn: this.cur().enabled })
            .selectedColor($r('app.color.accent'))
            .onChange((on: boolean) => {
              if (on !== this.cur().enabled) {
                void this.toggle(on);
              }
            })
        }
      }
      .width('100%')
      if (this.cur().error || this.cur().hint) {
        Text(this.cur().error ? this.cur().error : this.cur().hint)
          .fontSize(FontSize.SECTION)
          .fontColor(this.cur().error ? $r('app.color.danger') : $r('app.color.text_secondary'))
          .margin({ top: Space.S })
          .width('100%')
      }
      if (this.extrasLine()) {
        Text(this.extrasLine())
          .fontSize(FontSize.CAPTION)
          .fontFamily(MONO_FONT)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: Space.XS })
          .width('100%')
      }
      Row() {
        this.stat('收到', String(this.cur().countIn))
        this.stat('发出', String(this.cur().countOut))
        this.stat('错误', String(this.cur().countErr))
        this.stat('会话', String(this.cur().sessions))
      }
      .width('100%')
      .margin({ top: Space.M })
    }
    .padding(Space.L)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.XS })
  }

  @Builder
  qrCard() {
    Column() {
      if (!this.login || this.login.state === 'cancelled') {
        Text(this.isWx() ? '用已开通 ClawBot 插件的微信扫码；扫码人自动成为主人，通道自动上线。' :
          '用手机 App 扫码，自动创建机器人 / 应用并填好凭据。')
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
        Button(this.hasSecrets.length > 0 ? '重新扫码' : '开始扫码')
          .fontSize(FontSize.ROW)
          .backgroundColor($r('app.color.accent'))
          .fontColor($r('app.color.text_on_accent'))
          .margin({ top: Space.S })
          .onClick(() => {
            void this.startQr();
          })
      } else {
        Row() {
          StatusChip({ text: this.loginStateText(this.login.state), tone: this.loginTone(this.login.state) })
          Blank()
          if (!loginTerminal(this.login)) {
            Text('取消').fontSize(FontSize.ROW).fontColor($r('app.color.accent')).onClick(() => {
              void this.cancelQr();
            })
          } else if (this.login.state !== 'confirmed') {
            Text('重新开始').fontSize(FontSize.ROW).fontColor($r('app.color.accent')).onClick(() => {
              void this.startQr();
            })
          }
        }
        .width('100%')
        if (this.showQrImage()) {
          Column() {
            QRCode(this.login.qrContent)
              .width(220)
              .height(220)
              .color(Color.Black)
              .backgroundColor(Color.White)
          }
          .padding(Space.M)
          .backgroundColor(Color.White)
          .borderRadius(Radius.ROW)
          .margin({ top: Space.M })
          if (this.login.refreshes > 0) {
            Text(`二维码已自动刷新 ${this.login.refreshes} 次`)
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ top: Space.XS })
          }
        }
        if (this.login.error || this.login.hint) {
          Text(this.login.error ? this.login.error : this.login.hint)
            .fontSize(FontSize.SECTION)
            .fontColor(this.login.error ? $r('app.color.danger') : $r('app.color.text_secondary'))
            .margin({ top: Space.XS })
            .width('100%')
        }
        if (this.login.state === 'needs_pin') {
          Row({ space: Space.S }) {
            TextInput({ text: this.pin, placeholder: 'PIN（4–8 位数字）' })
              .type(InputType.Number)
              .maxLength(8)
              .fontFamily(MONO_FONT)
              .layoutWeight(1)
              .onChange((v: string) => {
                this.pin = v;
              })
            Button('提交')
              .fontSize(FontSize.ROW)
              .enabled(this.pin.length >= 4 && this.pin.length <= 8)
              .backgroundColor($r('app.color.accent'))
              .fontColor($r('app.color.text_on_accent'))
              .onClick(() => {
                void this.submitPin();
              })
          }
          .width('100%')
          .margin({ top: Space.S })
        }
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
  fieldRow(f: ChannelField) {
    Column() {
      Text(f.label)
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
      if (f.secret) {
        TextInput({
          text: this.secrets[f.key] !== undefined ? this.secrets[f.key] : '',
          placeholder: this.hasSecrets.indexOf(f.key) >= 0 ? '留空不修改' : '未设置'
        })
          .type(InputType.Password)
          .margin({ top: Space.XS })
          .onChange((v: string) => {
            this.setSecret(f.key, v);
          })
        Text((this.hasSecrets.indexOf(f.key) >= 0 ? '✓ 已设置 · 留空不修改' : '未设置') + (f.hint ? ' · ' + f.hint : ''))
          .fontSize(FontSize.CAPTION)
          .fontColor(this.hasSecrets.indexOf(f.key) >= 0 ? $r('app.color.success') : $r('app.color.text_tertiary'))
          .margin({ top: 2 })
          .width('100%')
      } else if (f.options.length > 0) {
        Row({ space: Space.XS }) {
          ForEach(f.options, (o: string) => {
            Text(o)
              .fontSize(FontSize.SECTION)
              .padding({ left: Space.M, right: Space.M, top: 5, bottom: 5 })
              .borderRadius(Radius.CHIP)
              .fontColor(this.fieldValue(f.key, f) === o ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
              .backgroundColor(this.fieldValue(f.key, f) === o ? $r('app.color.accent') : $r('app.color.field'))
              .onClick(() => {
                this.setValue(f.key, o);
              })
          }, (o: string) => o + (this.fieldValue(f.key, f) === o))
        }
        .margin({ top: Space.XS })
        .width('100%')
        if (f.hint) {
          Text(f.hint).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary')).margin({ top: 2 }).width('100%')
        }
      } else {
        TextInput({ text: this.values[f.key] !== undefined ? this.values[f.key] : '', placeholder: f.hint ? f.hint : f.label })
          .margin({ top: Space.XS })
          .onChange((v: string) => {
            this.setValue(f.key, v);
          })
        if (f.hint) {
          Text(f.hint).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary')).margin({ top: 2 }).width('100%')
        }
      }
    }
    .margin({ top: Space.M })
  }

  @Builder
  configCard() {
    Column() {
      Text('名称').fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary')).width('100%')
      TextInput({ text: this.label, placeholder: '名称' })
        .margin({ top: Space.XS })
        .onChange((v: string) => {
          this.label = v;
        })
      ForEach(this.fields(), (f: ChannelField) => {
        this.fieldRow(f)
      }, (f: ChannelField) => f.key)
      if (this.fields().length === 0) {
        Text('这个类型 App 还不认识：可以按插件文档填写键值。')
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: Space.M })
          .width('100%')
        if (this.hasSecrets.length > 0) {
          Text('已设置的凭据：' + this.hasSecrets.join(', ')).fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_secondary')).width('100%')
        }
        ForEach(Object.keys(this.config).filter((k: string) => typeof this.config[k] !== 'object'), (k: string) => {
          Text(`${k} = ${String(this.config[k])}`).fontSize(FontSize.CAPTION).fontFamily(MONO_FONT)
            .fontColor($r('app.color.text_secondary')).width('100%')
        }, (k: string) => k)
      }
      ForEach(this.extras, (x: ExtraKV) => {
        Row({ space: Space.XS }) {
          TextInput({ text: x.key, placeholder: '键' })
            .layoutWeight(1)
            .onChange((v: string) => {
              this.updateExtra(x.uid, v.trim(), null);
            })
          TextInput({ text: x.value, placeholder: x.secret ? '凭据值' : '值' })
            .type(x.secret ? InputType.Password : InputType.Normal)
            .layoutWeight(1.4)
            .onChange((v: string) => {
              this.updateExtra(x.uid, null, v);
            })
          Text('×').fontSize(20).fontColor($r('app.color.text_tertiary')).width(28).textAlign(TextAlign.Center)
            .onClick(() => {
              this.extras = this.extras.filter((y: ExtraKV) => y.uid !== x.uid);
            })
        }
        .margin({ top: Space.S })
        .width('100%')
      }, (x: ExtraKV) => String(x.uid))
      Row({ space: Space.S }) {
        Text('+ 凭据字段').fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).onClick(() => {
          this.addExtra(true);
        })
        Text('+ 配置项').fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).onClick(() => {
          this.addExtra(false);
        })
        Blank()
        Button(this.busy ? '保存中…' : '保存')
          .fontSize(FontSize.ROW)
          .enabled(!this.busy)
          .backgroundColor($r('app.color.accent'))
          .fontColor($r('app.color.text_on_accent'))
          .onClick(() => {
            void this.save();
          })
      }
      .width('100%')
      .margin({ top: Space.M })
      Text('凭据只写不读：保存后经加密通道交给宿主，App 不保存、宿主也不会回传明文。')
        .fontSize(FontSize.CAPTION)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ top: Space.S })
        .width('100%')
    }
    .padding(Space.L)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .margin({ left: Space.PAGE, right: Space.PAGE })
  }

  @Builder
  accessCard() {
    Column() {
      Row({ space: Space.XS }) {
        ForEach(this.modes(), (m: ModeItem) => {
          Text(m.label)
            .fontSize(FontSize.SECTION)
            .padding({ left: Space.M, right: Space.M, top: 5, bottom: 5 })
            .borderRadius(Radius.CHIP)
            .fontColor(this.currentMode() === m.mode ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
            .backgroundColor(this.currentMode() === m.mode ? $r('app.color.accent') : $r('app.color.field'))
            .onClick(() => {
              void this.setMode(m.mode);
            })
        }, (m: ModeItem) => m.mode + (this.currentMode() === m.mode))
      }
      .width('100%')
      Text(`主人 ${this.cur().owners} 人 · 已放行 ${this.cur().allowed} 人`)
        .fontSize(FontSize.CAPTION)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ top: Space.S })
        .width('100%')
      if (this.currentMode() === 'open') {
        Text('任何人都能让 DSH 执行任务，不建议在群里使用。')
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.danger'))
          .width('100%')
      }
      Row({ space: Space.M }) {
        Button('生成配对码')
          .fontSize(FontSize.SECTION)
          .backgroundColor($r('app.color.accent_surface'))
          .fontColor($r('app.color.accent'))
          .onClick(() => {
            void this.newPairCode();
          })
        if (this.pairCode) {
          Column() {
            Text(jStr(this.pairCode, 'code'))
              .fontSize(22)
              .fontFamily(MONO_FONT)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
            if (jNum(this.pairCode, 'expiresAt', 0) > 0) {
              Text('有效至 ' + formatTime(jNum(this.pairCode, 'expiresAt', 0))).fontSize(FontSize.CAPTION)
                .fontColor($r('app.color.text_tertiary'))
            }
          }
          .alignItems(HorizontalAlign.Start)
          Text('复制').fontSize(FontSize.SECTION).fontColor($r('app.color.accent')).onClick(() => {
            copyText(jStr(this.pairCode, 'code'), '已复制');
          })
        }
      }
      .width('100%')
      .margin({ top: Space.S })
      if (this.pairCode) {
        Text('让对方在 IM 里把这 8 位数字发给机器人即可加入（一次性）。')
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: Space.XS })
          .width('100%')
      }
    }
    .padding(Space.L)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .margin({ left: Space.PAGE, right: Space.PAGE })
  }

  @Builder
  testCard() {
    Column() {
      if (this.summary && targetKeys(this.summary.kind).length > 1) {
        Row({ space: Space.XS }) {
          ForEach(targetKeys(this.summary.kind), (k: string) => {
            Text(k)
              .fontSize(FontSize.CAPTION)
              .fontFamily(MONO_FONT)
              .padding({ left: Space.M, right: Space.M, top: 5, bottom: 5 })
              .borderRadius(Radius.CHIP)
              .fontColor(this.testKey === k ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
              .backgroundColor(this.testKey === k ? $r('app.color.accent') : $r('app.color.field'))
              .onClick(() => {
                this.testKey = k;
              })
          }, (k: string) => k + (this.testKey === k))
        }
        .width('100%')
      }
      TextInput({ text: this.testTarget, placeholder: '接收人 ' + this.testKey + '（' + this.targetHint(this.testKey) + '）' })
        .margin({ top: Space.S })
        .onChange((v: string) => {
          this.testTarget = v;
        })
      TextArea({ text: this.testText, placeholder: '内容' })
        .height(72)
        .margin({ top: Space.S })
        .onChange((v: string) => {
          this.testText = v;
        })
      Row() {
        Blank()
        Button('发送')
          .fontSize(FontSize.ROW)
          .enabled(this.testText.trim() !== '' && (this.isWx() || this.testTarget.trim() !== ''))
          .backgroundColor($r('app.color.accent'))
          .fontColor($r('app.color.text_on_accent'))
          .onClick(() => {
            void this.sendTest();
          })
      }
      .width('100%')
      .margin({ top: Space.S })
    }
    .padding(Space.L)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .margin({ left: Space.PAGE, right: Space.PAGE })
  }

  @Builder
  body() {
    Column() {
      this.headCard()
      if (this.cur().window === 'closed') {
        InfoBanner({ text: '微信 24 小时窗口已过：回复和推送会失败。先在微信里给 ClawBot 发一条消息即可重新打开。', tone: 'warn' })
      }
      if (this.kind && kindExternal(this.kind)) {
        InfoBanner({ text: '这个通道由官方插件管理，请在电脑端按官方说明配置。', tone: 'info' })
      }
      if (this.qrCapable()) {
        SectionTitle({ text: this.isWx() ? '扫码绑定微信' : '扫码创建 / 绑定' })
        this.qrCard()
      }
      if (this.showConfig()) {
        SectionTitle({ text: '配置' })
        this.configCard()
      }
      SectionTitle({ text: '谁可以对话' })
      this.accessCard()
      if (this.sessions.length > 0) {
        SectionTitle({ text: '会话' })
        Column() {
          ForEach(this.sessions, (s: Record<string, Object>, i: number) => {
            Column() {
              if (i > 0) {
                Divider().color($r('app.color.divider')).margin({ left: Space.M })
              }
              Row() {
                Text(jStr(s, 'title') ? jStr(s, 'title') : jStr(s, 'routeKey'))
                  .fontSize(FontSize.ROW)
                  .fontColor($r('app.color.text_primary'))
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                if (jNum(s, 'lastAt', 0) > 0) {
                  Text(formatTime(jNum(s, 'lastAt', 0))).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
                }
                Text('›').fontSize(18).fontColor($r('app.color.text_tertiary')).margin({ left: Space.S })
              }
              .width('100%')
              .padding({ left: Space.M, right: Space.M, top: Space.M, bottom: Space.M })
              .onClick(() => {
                if (jStr(s, 'sessionId')) {
                  router.pushUrl({ url: 'pages/ChatPage', params: { 'sessionId': jStr(s, 'sessionId'), 'title': jStr(s, 'title') } });
                }
              })
            }
          }, (s: Record<string, Object>, i: number) => jStr(s, 'sessionId') + i)
        }
        .backgroundColor($r('app.color.surface_raised'))
        .borderRadius(Radius.GROUP)
        .border({ width: 1, color: $r('app.color.card_border') })
        .margin({ left: Space.PAGE, right: Space.PAGE })
      }
      if (this.showTest()) {
        SectionTitle({ text: '测试推送' })
        this.testCard()
      }
      if (this.logs.length > 0) {
        SectionTitle({ text: '最近日志' })
        Column() {
          ForEach(this.logs, (l: ChannelLog, i: number) => {
            Column() {
              if (i > 0) {
                Divider().color($r('app.color.divider')).margin({ left: Space.M })
              }
              Column() {
                Row() {
                  Text(l.event).fontSize(FontSize.ROW).fontWeight(FontWeight.Medium)
                    .fontColor(l.level === 'error' ? $r('app.color.danger') : (l.level === 'warn' ? $r('app.color.warning') : $r('app.color.text_primary')))
                    .layoutWeight(1)
                  Text(formatTime(l.ts)).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
                }
                .width('100%')
                if (l.detail) {
                  Text(l.detail).fontSize(FontSize.CAPTION).fontFamily(MONO_FONT).fontColor($r('app.color.text_secondary'))
                    .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                }
              }
              .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
            }
          }, (l: ChannelLog) => String(l.seq))
        }
        .backgroundColor($r('app.color.surface_raised'))
        .borderRadius(Radius.GROUP)
        .border({ width: 1, color: $r('app.color.card_border') })
        .margin({ left: Space.PAGE, right: Space.PAGE })
      }
    }
    .width('100%')
    .padding({ bottom: Space.XXL })
  }

  build() {
    Column() {
      PageHeader({
        title: this.summary ? this.summary.label : this.title,
        subtitle: this.summary ? kindLabel(this.summary.kind, this.kind ? this.kind.label : '') + ' · ' + this.summary.id : '',
        actionText: '删除',
        onBack: () => {
          router.back();
        },
        onAction: () => {
          void this.confirmDelete();
        }
      })
      if (this.loading && !this.summary) {
        Column() {
          LoadingProgress().width(36).height(36)
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (!this.summary) {
        Column() {
          EmptyState({ glyph: '!', title: '加载失败', text: this.errorText })
          Button('重试')
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .onClick(() => {
              void this.load(false);
            })
        }
        .layoutWeight(1)
      } else {
        Scroll() {
          this.body()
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
