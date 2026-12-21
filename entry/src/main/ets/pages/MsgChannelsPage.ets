/**
 * 消息通道（1.0.6，对齐安卓 1.0.10–1.0.12）：管理 DSH 插件 dsh-mobile-channels
 * （企业微信 / 飞书 / 微信 ClawBot / 钉钉 / Telegram / QQ …消息进 DSH 会话，回复自动回推）。
 * 全部请求经移动端插件的 extension/data 转发（common/MobileChannels.ets），不改移动端插件。
 *
 * 能力探测：没装 / 装错 profile / 加载失败 / 没重启时显示对应说明与安装命令，不报错；
 * 就绪后三个标签：通道（启停、状态、计数、待审批角标、QQ 卡片）/ 待审批（同意 / 拒绝，3 秒刷新）/ 日志。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { jObj, jStr } from '../common/Companion';
import {
  ChannelApproval, ChannelKind, ChannelLog, ChannelsInfo, ChannelsProbe, ChannelSummary, MC_FIND_PROFILE_COMMAND,
  MC_INSTALL_COMMAND, MC_PLUGIN_VERSION, MC_REPO_URL, MobileChannelsApi, StateChip, channelStateChip, infoKind,
  infoQqApi, infoReadOnly, infoStandby, infoStandbyHolder, kindExternal, kindLabel, maturityLabel, mcErrText,
  mcManualCommand, parseChannel, qqStateChip
} from '../common/MobileChannels';
import { FontSize, MONO_FONT, Radius, Space } from '../common/Design';
import { formatTime, openLinkOrCopy } from '../common/Util';
import { CmdBox, EmptyState, InfoBanner, KindBadge, PageHeader, SectionTitle, StatusChip, Tag } from '../components/Ui';
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay } from '../components/NavDrawer';

interface TabItem {
  index: number;
  label: string;
}

@Entry
@Component
struct MsgChannelsPage {
  @State showDrawer: boolean = false;
  @State loading: boolean = true;
  @State errorText: string = '';
  @State probe: ChannelsProbe | null = null;
  @State channels: ChannelSummary[] = [];
  @State pending: ChannelApproval[] = [];
  @State recent: ChannelApproval[] = [];
  @State logs: ChannelLog[] = [];
  @State logsLoaded: boolean = false;
  @State tab: number = 0;
  @State busyIds: string[] = [];
  @State adding: boolean = false;
  @State pickKind: ChannelKind | null = null;
  @State newLabel: string = '';
  @State creating: boolean = false;
  @State integrationKind: ChannelKind | null = null;
  @State integration: Record<string, Object> | null = null;
  @State integrationError: string = '';
  private mc: MobileChannelsApi | null = null;
  private timer: number = -1;
  private tick: number = 0;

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
    this.timer = setInterval(() => {
      this.onTick();
    }, 3000);
  }

  aboutToDisappear(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  onPageShow(): void {
    if (this.mc && this.probe && this.probe.kind === 'ready') {
      void this.load(true);
    }
  }

  /** 审批页 3 秒、其余 6 秒刷新一次（只在插件就绪时）。 */
  private onTick(): void {
    if (!this.probe || this.probe.kind !== 'ready' || this.loading) {
      return;
    }
    this.tick++;
    if (this.tab === 2) {
      if (this.tick % 2 === 0) {
        void this.loadLogs();
      }
    } else if (this.tab === 1 || this.tick % 2 === 0) {
      void this.load(true);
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
      const p: ChannelsProbe = await this.mc.probe();
      if (p.kind === 'ready') {
        const list: ChannelSummary[] = await this.mc.channels();
        let ap: ChannelApproval[][] = [[], []];
        try {
          ap = await this.mc.approvals();
        } catch (e) {
          ap = [[], []];
        }
        this.channels = list;
        this.pending = ap[0];
        this.recent = ap[1];
      }
      this.probe = p;
    } catch (e) {
      if (!silent) {
        this.errorText = mcErrText(e as Object);
      }
    } finally {
      this.loading = false;
    }
  }

  async loadLogs(): Promise<void> {
    if (!this.mc) {
      return;
    }
    try {
      this.logs = (await this.mc.logs('', 200)).slice(0, 300);
    } catch (e) {
      // 保留旧日志
    }
    this.logsLoaded = true;
  }

  private info(): ChannelsInfo | null {
    return this.probe && this.probe.info ? this.probe.info : null;
  }

  private readOnly(): boolean {
    const i: ChannelsInfo | null = this.info();
    return i !== null && infoReadOnly(i);
  }

  private subtitle(): string {
    const i: ChannelsInfo | null = this.info();
    if (!i) {
      return T('wecom_feishu_wechat_dingtalk');
    }
    return `dsh-mobile-channels v${i.version}` + (i.mode ? ` · ${i.mode}` : '');
  }

  private tabs(): TabItem[] {
    const a: TabItem = { index: 0, label: TF('channel_2', this.channels.length) };
    const b: TabItem = { index: 1, label: T('awaiting_approval') + (this.pending.length > 0 ? ` ${this.pending.length}` : '') };
    const c: TabItem = { index: 2, label: T('logs') };
    return [a, b, c];
  }

  private isBusy(id: string): boolean {
    return this.busyIds.indexOf(id) >= 0;
  }

  private setBusy(id: string, on: boolean): void {
    const rest: string[] = this.busyIds.filter((x: string) => x !== id);
    if (on) {
      rest.push(id);
    }
    this.busyIds = rest;
  }

  async toggle(c: ChannelSummary, on: boolean): Promise<void> {
    if (!this.mc) {
      return;
    }
    this.setBusy(c.id, true);
    try {
      await this.mc.setEnabled(c.id, on);
      await this.load(true);
    } catch (e) {
      promptAction.showToast({ message: mcErrText(e as Object) });
    }
    this.setBusy(c.id, false);
  }

  async decide(a: ChannelApproval, ok: boolean): Promise<void> {
    if (!this.mc) {
      return;
    }
    this.setBusy(a.id, true);
    try {
      await this.mc.decide(a.id, ok);
      promptAction.showToast({ message: ok ? T('approved_2') : T('rejected') });
    } catch (e) {
      promptAction.showToast({ message: mcErrText(e as Object) });
    }
    this.setBusy(a.id, false);
    await this.load(true);
  }

  private openChannel(c: ChannelSummary): void {
    router.pushUrl({ url: 'pages/MsgChannelPage', params: { 'id': c.id, 'title': c.label } });
  }

  private openQq(): void {
    router.pushUrl({ url: 'pages/QqBotPage' });
  }

  private loginText(k: ChannelKind): string {
    if (kindExternal(k)) {
      return T('uses_the_official_plugin_tap_for');
    }
    if (k.login === 'qr') {
      return T('bind_by_scanning_with_phone');
    }
    if (k.login === 'both') {
      return T('scan_to_create_or_enter_credentials');
    }
    return T('enter_open_platform_credentials');
  }

  private pickType(k: ChannelKind): void {
    if (kindExternal(k)) {
      this.adding = false;
      if (k.externalIntegration === 'qqbot' || k.kind === 'qq') {
        this.openQq();
      } else {
        void this.showIntegration(k);
      }
      return;
    }
    this.pickKind = k;
    this.newLabel = kindLabel(k.kind, k.label);
  }

  async showIntegration(k: ChannelKind): Promise<void> {
    if (!this.mc) {
      return;
    }
    this.integrationKind = k;
    this.integration = null;
    this.integrationError = '';
    try {
      this.integration = await this.mc.integration(k.externalIntegration ? k.externalIntegration : k.kind);
    } catch (e) {
      this.integrationError = mcErrText(e as Object);
    }
  }

  async createChannel(): Promise<void> {
    if (!this.mc || !this.pickKind || this.creating) {
      return;
    }
    this.creating = true;
    try {
      const r: Record<string, Object> = await this.mc.create(this.pickKind.kind, this.newLabel, false);
      const ch: Record<string, Object> | null = jObj(r, 'channel');
      this.adding = false;
      this.pickKind = null;
      await this.load(true);
      if (ch) {
        this.openChannel(parseChannel(ch));
      }
    } catch (e) {
      promptAction.showToast({ message: mcErrText(e as Object) });
    }
    this.creating = false;
  }

  private channelLabelOf(id: string): string {
    for (const c of this.channels) {
      if (c.id === id) {
        return c.label;
      }
    }
    return id;
  }

  private channelKindOf(id: string): string {
    for (const c of this.channels) {
      if (c.id === id) {
        return c.kind;
      }
    }
    return '';
  }

  private chipFor(c: ChannelSummary): StateChip {
    return channelStateChip(!c.enabled && c.state === 'stopped' ? 'stopped' : c.state);
  }

  private qqRow(): Record<string, Object> | null {
    const i: ChannelsInfo | null = this.info();
    if (!i) {
      return null;
    }
    return jObj(jObj(i.raw, 'integrations'), 'qqbot');
  }

  private showQqRow(): boolean {
    const i: ChannelsInfo | null = this.info();
    return i !== null && (this.qqRow() !== null || infoKind(i, 'qq') !== null);
  }

  private qqChip(): StateChip {
    const i: ChannelsInfo | null = this.info();
    const q: Record<string, Object> | null = this.qqRow();
    const st: string = jStr(q, 'state');
    if (i && !infoQqApi(i) && q !== null && st !== 'not-installed') {
      const c: StateChip = { text: T('plugin_upgrade_needed'), tone: 'bad' };
      return c;
    }
    if (st === 'needs-config') {
      const c: StateChip = { text: T('bind'), tone: 'neutral' };
      return c;
    }
    if (!st) {
      const c: StateChip = { text: T('view'), tone: 'neutral' };
      return c;
    }
    return qqStateChip(st);
  }

  private deciderLabel(d: string): string {
    if (!d) {
      return '';
    }
    if (d === 'app') {
      return 'App';
    }
    if (d.startsWith('im:')) {
      return T('in_im');
    }
    if (d === 'timeout') {
      return T('timed_out');
    }
    return d;
  }

  private outcomeChip(o: string): StateChip {
    if (o === 'allowed-once') {
      const c: StateChip = { text: T('approved_2'), tone: 'ok' };
      return c;
    }
    if (o === 'rejected') {
      const c: StateChip = { text: T('rejected'), tone: 'bad' };
      return c;
    }
    const c: StateChip = { text: T('cancelled'), tone: 'neutral' };
    return c;
  }

  private guideTitle(p: ChannelsProbe): string {
    if (p.kind === 'not-running') {
      return T('message_channels_plugin_not_running');
    }
    if (p.presence === 'loaded') {
      return T('the_plugin_is_running_but_isn_t');
    }
    if (p.presence === 'failed') {
      return T('message_channels_plugin_failed_to');
    }
    return T('the_message_channels_plugin_needs_to');
  }

  private guideText(p: ChannelsProbe): string {
    if (p.kind === 'not-running') {
      return T('the_plugin_is_registered_but_its');
    }
    if (p.presence === 'loaded') {
      return T('the_message_channels_plugin_is_2') +
        TF('upgrade_to_with_the_command_below_it', MC_PLUGIN_VERSION);
    }
    if (p.presence === 'failed') {
      return T('the_message_channels_plugin_is');
    }
    return T('bring_messages_from_wecom_feishu');
  }

  private presenceText(p: ChannelsProbe): string {
    if (p.presence === 'loaded') {
      return T('dsh_mobile_channels_is_in_the');
    }
    if (p.presence === 'absent') {
      return T('dsh_mobile_channels_is_not_in_the');
    }
    if (p.presence === 'failed') {
      return T('dsh_mobile_channels_failed_to_load');
    }
    return '';
  }

  /* ── 构建 ── */

  private probeNow(): ChannelsProbe {
    if (this.probe) {
      return this.probe;
    }
    const p: ChannelsProbe = { kind: 'not-installed', detail: '', presence: 'unknown', profile: '', info: null };
    return p;
  }

  @Builder
  installGuide() {
    Column() {
      EmptyState({ glyph: '✉', title: this.guideTitle(this.probeNow()), text: this.guideText(this.probeNow()) })
      if (this.probeNow().kind === 'not-running') {
        SectionTitle({ text: T('restart_dsh_on_the_computer_where_it') })
        Text(T('restart_dsh_the_way_you_usually') +
          T('for_the_daemon_form_check_systemctl'))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE })
      }
      SectionTitle({ text: T('run_on_the_computer_where_dsh_runs_3') })
      CmdBox({ cmd: MC_INSTALL_COMMAND })
      Text(T('run_as_the_normal_user_that_runs_dsh') +
        T('after_installing_restart_dsh_the_way'))
        .fontSize(FontSize.CAPTION)
        .fontColor($r('app.color.text_tertiary'))
        .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.XS })
      SectionTitle({ text: this.probeNow().profile ? TF('or_install_manually_into_this_dshs', this.probeNow().profile) : T('or_install_manually_into_the_profile') })
      if (!this.probeNow().profile) {
        Text(T('first_find_which_profile_has_the'))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE })
        CmdBox({ cmd: MC_FIND_PROFILE_COMMAND })
      }
      CmdBox({ cmd: mcManualCommand(this.probeNow().profile) })
      InfoBanner({
        text: T('the_message_channels_plugin_must_be') +
          T('this_phone_also_needs_write'),
        tone: 'info'
      })
      Row({ space: Space.S }) {
        Button(T('check_again'))
          .fontSize(FontSize.ROW)
          .backgroundColor($r('app.color.accent'))
          .fontColor($r('app.color.text_on_accent'))
          .onClick(() => {
            void this.load(false);
          })
        Button(T('troubleshooting_2'))
          .fontSize(FontSize.ROW)
          .backgroundColor($r('app.color.accent_surface'))
          .fontColor($r('app.color.accent'))
          .onClick(() => {
            openLinkOrCopy(this.ctx(), MC_REPO_URL + T('troubleshooting'));
          })
      }
      .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
      .width('100%')
      if (this.probeNow().detail) {
        Text(T('probe_result') + this.probeNow().detail + this.presenceText(this.probeNow()))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.S, bottom: Space.XXL })
      }
    }
    .width('100%')
  }

  @Builder
  channelCard(c: ChannelSummary) {
    Column() {
      Row() {
        Stack({ alignContent: Alignment.TopEnd }) {
          KindBadge({ kind: c.kind, badgeSize: 44 })
          if (c.pendingApprovals > 0) {
            Text(String(c.pendingApprovals))
              .fontSize(FontSize.MICRO)
              .fontColor(Color.White)
              .backgroundColor($r('app.color.danger'))
              .borderRadius(8)
              .padding({ left: 5, right: 5 })
              .height(16)
          }
        }
        Column() {
          Text(c.label)
            .fontSize(FontSize.TITLE)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(kindLabel(c.kind, '') + ' · ' + c.id)
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: Space.M })
        if (this.isBusy(c.id)) {
          LoadingProgress().width(24).height(24)
        } else {
          Toggle({ type: ToggleType.Switch, isOn: c.enabled })
            .enabled(!this.readOnly() && c.state !== 'external')
            .selectedColor($r('app.color.accent'))
            .onChange((on: boolean) => {
              if (on !== c.enabled) {
                void this.toggle(c, on);
              }
            })
        }
      }
      .width('100%')
      Row({ space: Space.S }) {
        StatusChip({ text: this.chipFor(c).text, tone: this.chipFor(c).tone })
        if (c.window === 'closed') {
          StatusChip({ text: T('n_24h_window_expired'), tone: 'bad' })
        }
        Blank()
        Text(`↓${c.countIn}  ↑${c.countOut}` + (c.countErr > 0 ? `  ⚠${c.countErr}` : '') + TF('sessions', c.sessions))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
      }
      .width('100%')
      .margin({ top: Space.S })
      if (c.error || c.hint) {
        Text(c.error ? c.error : c.hint)
          .fontSize(FontSize.SECTION)
          .fontColor(c.error ? $r('app.color.danger') : $r('app.color.text_secondary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: Space.XS })
          .width('100%')
      }
    }
    .padding(Space.M)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
    .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XS, bottom: Space.XS })
    .onClick(() => {
      this.openChannel(c);
    })
  }

  @Builder
  qqCard() {
    Row() {
      KindBadge({ kind: 'qq', badgeSize: 44 })
      Column() {
        Text(T('qq_bot')).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_primary'))
        Text(T('tencent_official_plugin') + (jStr(this.qqRow(), 'version') ? ' · ' + jStr(this.qqRow(), 'version') : ''))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: Space.M })
      StatusChip({ text: this.qqChip().text, tone: this.qqChip().tone })
    }
    .width('100%')
    .padding(Space.M)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
    .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XS, bottom: Space.XS })
    .onClick(() => {
      this.openQq();
    })
  }

  @Builder
  channelList() {
    Column() {
      if (this.readOnly()) {
        InfoBanner({ text: TF('the_host_plugins_management_api_is', this.info() ? this.info()!.apiVersion : 0), tone: 'warn' })
      }
      if (this.channels.length === 0) {
        EmptyState({ glyph: '✉', title: T('no_channels_yet'), text: T('tap_add_at_the_top_right_and_choose') })
        if (this.showQqRow()) {
          this.qqCard()
        }
        SectionTitle({ text: T('types_supported_by_the_host') })
        Column() {
          ForEach(this.info() ? this.info()!.kinds : [], (k: ChannelKind, i: number) => {
            Column() {
              if (i > 0) {
                Divider().color($r('app.color.divider')).margin({ left: 60 })
              }
              Row() {
                KindBadge({ kind: k.kind, badgeSize: 36 })
                Text(kindLabel(k.kind, k.label))
                  .fontSize(FontSize.BODY)
                  .fontColor($r('app.color.text_primary'))
                  .layoutWeight(1)
                  .margin({ left: Space.M })
                if (maturityLabel(k.maturity)) {
                  Tag({ text: maturityLabel(k.maturity) })
                }
              }
              .width('100%')
              .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
            }
          }, (k: ChannelKind) => k.kind)
        }
        .backgroundColor($r('app.color.surface_raised'))
        .borderRadius(Radius.GROUP)
        .border({ width: 1, color: $r('app.color.card_border') })
        .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
        .margin({ left: Space.PAGE, right: Space.PAGE })
      } else {
        ForEach(this.channels, (c: ChannelSummary) => {
          this.channelCard(c)
        }, (c: ChannelSummary) => c.id + c.state + String(c.enabled) + this.isBusy(c.id) + c.pendingApprovals + c.countIn + c.countOut)
        if (this.showQqRow()) {
          this.qqCard()
        }
      }
    }
    .width('100%')
    .padding({ bottom: Space.XXL })
  }

  @Builder
  approvalList() {
    Column() {
      if (this.pending.length === 0) {
        EmptyState({
          glyph: '✓', title: T('nothing_to_approve'),
          text: T('when_a_session_in_im_wants_to_run_a')
        })
      }
      ForEach(this.pending, (a: ChannelApproval) => {
        Column() {
          Row() {
            KindBadge({ kind: this.channelKindOf(a.channelId), badgeSize: 36 })
            Column() {
              Text(a.toolName ? a.toolName : T('tool_call'))
                .fontSize(FontSize.ROW)
                .fontFamily(MONO_FONT)
                .fontColor($r('app.color.text_primary'))
              Text(this.channelLabelOf(a.channelId) + (a.createdAt > 0 ? ' · ' + formatTime(a.createdAt) : ''))
                .fontSize(FontSize.CAPTION)
                .fontColor($r('app.color.text_tertiary'))
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            .margin({ left: Space.S })
            if (a.expiresAt > 0) {
              Text(T('expires') + formatTime(a.expiresAt)).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
            }
          }
          .width('100%')
          if (a.reason) {
            Text(a.reason)
              .fontSize(FontSize.SECTION)
              .fontFamily(MONO_FONT)
              .fontColor($r('app.color.text_primary'))
              .maxLines(8)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .padding(Space.S)
              .backgroundColor($r('app.color.code_bg'))
              .borderRadius(Radius.COMPACT)
              .width('100%')
              .margin({ top: Space.S })
          }
          Row({ space: Space.S }) {
            Blank()
            Button(T('reject'))
              .fontSize(FontSize.ROW)
              .enabled(!this.isBusy(a.id))
              .backgroundColor($r('app.color.danger_surface'))
              .fontColor($r('app.color.danger'))
              .onClick(() => {
                void this.decide(a, false);
              })
            Button(T('approve_2'))
              .fontSize(FontSize.ROW)
              .enabled(!this.isBusy(a.id))
              .backgroundColor($r('app.color.accent'))
              .fontColor($r('app.color.text_on_accent'))
              .onClick(() => {
                void this.decide(a, true);
              })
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
      }, (a: ChannelApproval) => a.id + this.isBusy(a.id))
      if (this.recent.length > 0) {
        SectionTitle({ text: T('recently_handled') })
        Column() {
          ForEach(this.recent.slice(0, 20), (a: ChannelApproval, i: number) => {
            Column() {
              if (i > 0) {
                Divider().color($r('app.color.divider')).margin({ left: Space.M })
              }
              Row() {
                Column() {
                  Text(a.toolName ? a.toolName : '—').fontSize(FontSize.ROW).fontFamily(MONO_FONT)
                    .fontColor($r('app.color.text_primary'))
                  Text([this.channelLabelOf(a.channelId), this.deciderLabel(a.decidedBy),
                    a.createdAt > 0 ? formatTime(a.createdAt) : ''].filter((x: string) => !!x).join(' · '))
                    .fontSize(FontSize.CAPTION)
                    .fontColor($r('app.color.text_tertiary'))
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                StatusChip({ text: this.outcomeChip(a.outcome).text, tone: this.outcomeChip(a.outcome).tone })
              }
              .width('100%')
              .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
            }
          }, (a: ChannelApproval) => 'r' + a.id)
        }
        .backgroundColor($r('app.color.surface_raised'))
        .borderRadius(Radius.GROUP)
        .border({ width: 1, color: $r('app.color.card_border') })
        .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
        .margin({ left: Space.PAGE, right: Space.PAGE })
      }
    }
    .width('100%')
    .padding({ bottom: Space.XXL })
  }

  @Builder
  logRow(l: ChannelLog) {
    Row() {
      Circle({ width: 7, height: 7 })
        .fill(l.level === 'error' ? $r('app.color.danger') : (l.level === 'warn' ? $r('app.color.warning') : $r('app.color.text_tertiary')))
        .margin({ top: 6, right: Space.S })
      Column() {
        Row() {
          Text(l.event)
            .fontSize(FontSize.ROW)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(formatTime(l.ts)).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
        }
        .width('100%')
        if (l.channel || l.detail) {
          Text([this.channelLabelOf(l.channel), l.detail].filter((x: string) => !!x).join(' · '))
            .fontSize(FontSize.CAPTION)
            .fontFamily(MONO_FONT)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .alignItems(VerticalAlign.Top)
    .width('100%')
    .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
  }

  @Builder
  logList() {
    Column() {
      if (!this.logsLoaded) {
        LoadingProgress().width(32).height(32).margin({ top: Space.XXL })
      } else if (this.logs.length === 0) {
        EmptyState({ glyph: '≡', title: T('no_logs_yet'), text: '' })
      } else {
        Text(T('credential_fields_are_masked_by_the'))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.S, bottom: Space.XS })
          .width('100%')
        Column() {
          ForEach(this.logs, (l: ChannelLog, i: number) => {
            Column() {
              if (i > 0) {
                Divider().color($r('app.color.divider')).margin({ left: Space.M })
              }
              this.logRow(l)
            }
          }, (l: ChannelLog) => String(l.seq))
        }
        .backgroundColor($r('app.color.surface_raised'))
        .borderRadius(Radius.GROUP)
        .border({ width: 1, color: $r('app.color.card_border') })
        .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
        .margin({ left: Space.PAGE, right: Space.PAGE })
      }
    }
    .width('100%')
    .padding({ bottom: Space.XXL })
  }

  @Builder
  addPanel() {
    Column() {
      Column() {
        Text(this.pickKind ? kindLabel(this.pickKind.kind, this.pickKind.label) : T('choose_channel_type'))
          .fontSize(FontSize.HEADER)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .width('100%')
        if (!this.pickKind) {
          Scroll() {
            Column() {
              ForEach(this.info() ? this.info()!.kinds : [], (k: ChannelKind) => {
                Row() {
                  KindBadge({ kind: k.kind, badgeSize: 36 })
                  Column() {
                    Text(kindLabel(k.kind, k.label)).fontSize(FontSize.BODY).fontColor($r('app.color.text_primary'))
                    Text(this.loginText(k)).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  .margin({ left: Space.M })
                  if (maturityLabel(k.maturity)) {
                    Tag({ text: maturityLabel(k.maturity) })
                  }
                }
                .width('100%')
                .padding({ top: Space.S, bottom: Space.S })
                .onClick(() => {
                  this.pickType(k);
                })
              }, (k: ChannelKind) => k.kind)
            }
          }
          .constraintSize({ maxHeight: 420 })
          .margin({ top: Space.S })
        } else {
          Text(this.loginText(this.pickKind))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: Space.S })
            .width('100%')
          TextInput({ text: this.newLabel, placeholder: T('name') })
            .margin({ top: Space.M })
            .onChange((v: string) => {
              this.newLabel = v;
            })
          Text(T('after_creating_fill_in_credentials'))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: Space.XS })
            .width('100%')
        }
        Row({ space: Space.S }) {
          Blank()
          Button(this.pickKind ? T('back_2') : T('cancel'))
            .fontSize(FontSize.ROW)
            .enabled(!this.creating)
            .backgroundColor($r('app.color.field'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => {
              if (this.pickKind) {
                this.pickKind = null;
              } else {
                this.adding = false;
              }
            })
          if (this.pickKind) {
            Button(this.creating ? T('creating') : T('create'))
              .fontSize(FontSize.ROW)
              .enabled(!this.creating)
              .backgroundColor($r('app.color.accent'))
              .fontColor($r('app.color.text_on_accent'))
              .onClick(() => {
                void this.createChannel();
              })
          }
        }
        .width('100%')
        .margin({ top: Space.M })
      }
      .padding(Space.L)
      .backgroundColor($r('app.color.surface_raised'))
      .borderRadius(Radius.SHEET)
      .width('90%')
      .onClick(() => {
        // 吞掉点击，避免冒到遮罩上关掉面板
      })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
    .onClick(() => {
      if (!this.creating) {
        this.adding = false;
        this.pickKind = null;
      }
    })
  }

  @Builder
  integrationPanel() {
    Column() {
      Column() {
        Row() {
          KindBadge({ kind: this.integrationKind ? this.integrationKind.kind : '', badgeSize: 40 })
          Text(this.integrationKind ? kindLabel(this.integrationKind.kind, this.integrationKind.label) : '')
            .fontSize(FontSize.HEADER)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .margin({ left: Space.M })
        }
        .width('100%')
        Scroll() {
          Column() {
            if (this.integrationError) {
              Text(this.integrationError).fontSize(FontSize.SECTION).fontColor($r('app.color.danger'))
            } else if (!this.integration) {
              LoadingProgress().width(28).height(28)
            } else {
              StatusChip({ text: qqStateChip(jStr(this.integration, 'state')).text, tone: qqStateChip(jStr(this.integration, 'state')).tone })
              if (jStr(this.integration, 'hint')) {
                Text(jStr(this.integration, 'hint')).fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary'))
                  .margin({ top: Space.S }).width('100%')
              }
              ForEach([jStr(jObj(this.integration, 'install'), 'command'), jStr(jObj(this.integration, 'install'), 'commandMirror'),
                jStr(jObj(this.integration, 'install'), 'script')].filter((x: string) => !!x), (cmd: string) => {
                CmdBox({ cmd: cmd })
              }, (cmd: string) => cmd)
              if (jStr(jObj(this.integration, 'install'), 'then')) {
                Text(jStr(jObj(this.integration, 'install'), 'then')).fontSize(FontSize.CAPTION)
                  .fontColor($r('app.color.text_tertiary')).width('100%')
              }
            }
          }
          .alignItems(HorizontalAlign.Start)
        }
        .constraintSize({ maxHeight: 420 })
        .margin({ top: Space.M })
        Row() {
          Blank()
          Button(T('close'))
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.field'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => {
              this.integrationKind = null;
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
        // 吞掉点击，避免冒到遮罩上关掉面板
      })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
  }

  build() {
    Stack() {
      Column() {
        PageHeader({
        showMenu: true, onMenu: () => { this.showDrawer = true; },
          title: T('message_channels'), subtitle: this.subtitle(),
          actionText: this.probe && this.probe.kind === 'ready' && this.tab === 0 && !this.readOnly() ? T('add') : T('refresh'),
          onBack: () => {
            router.back();
          },
          onAction: () => {
            if (this.probe && this.probe.kind === 'ready' && this.tab === 0 && !this.readOnly()) {
              this.adding = true;
              this.pickKind = null;
            } else {
              void this.load(false);
              if (this.tab === 2) {
                void this.loadLogs();
              }
            }
          }
        })
        if (this.probe && this.probe.kind === 'ready') {
          if (this.info() && infoStandby(this.info()!)) {
            InfoBanner({
              text: TF('message_channels_are_being_run_by', infoStandbyHolder(this.info()!)) +
                T('or_stop_it_this_process_takes_over'),
              tone: 'warn'
            })
          }
          Row() {
            ForEach(this.tabs(), (t: TabItem) => {
              Column() {
                Text(t.label)
                  .fontSize(FontSize.ROW)
                  .fontWeight(this.tab === t.index ? FontWeight.Medium : FontWeight.Normal)
                  .fontColor(this.tab === t.index ? $r('app.color.accent') : $r('app.color.text_secondary'))
                  .padding({ top: Space.S, bottom: Space.S })
                Row()
                  .width(28)
                  .height(2)
                  .borderRadius(1)
                  .backgroundColor(this.tab === t.index ? $r('app.color.accent') : Color.Transparent)
              }
              .layoutWeight(1)
              .onClick(() => {
                  this.tab = t.index;
                  if (t.index === 2 && !this.logsLoaded) {
                    void this.loadLogs();
                  }
                })
            }, (t: TabItem) => t.label + (this.tab === t.index))
          }
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE })
        }
        if (this.loading && !this.probe) {
          Column() {
            LoadingProgress().width(36).height(36)
            Text(T('probing_the_message_channels_plugin')).fontSize(FontSize.SECTION).fontColor($r('app.color.text_tertiary')).margin({ top: Space.S })
          }
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (!this.probe) {
          Column() {
            InfoBanner({ text: this.errorText ? this.errorText : T('failed_to_load'), tone: 'error', actionText: T('retry'), onAction: () => {
              void this.load(false);
            } })
          }
          .layoutWeight(1)
        } else {
          Scroll() {
            Column() {
              if (this.probe.kind !== 'ready') {
                this.installGuide()
              } else if (this.tab === 0) {
                this.channelList()
              } else if (this.tab === 1) {
                this.approvalList()
              } else {
                this.logList()
              }
            }
            .width('100%')
            .padding({ top: Space.XS })
          }
          .layoutWeight(1)
          .align(Alignment.Top)
          .scrollBar(BarState.Off)
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.bg_subtle'))

      if (this.adding) {
        this.addPanel()
      }
      if (this.integrationKind) {
        this.integrationPanel()
      }

      NavDrawerOverlay({ current: 'pages/MsgChannelsPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
  }
}
