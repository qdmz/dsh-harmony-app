/**
 * 设置页（纵向分组，系统返回先关二级内容再退页）。
 *
 *  - 已配对的电脑（多宿主）：列表显示全部已配对宿主与当前标记，点选切换当前宿主；
 *    「配对另一台电脑」进配对页（新宿主加入列表并设为当前，不覆盖旧的）；
 *    每条可单独删除（二次确认，只删该条凭据与它的缓存；删当前条则切到剩余第一条）。
 *  - 当前连接：当前宿主的电脑名、实例 ID、当前地址；候选地址列表（点选切换首选），
 *    从宿主 /connection-info 刷新候选；「测试连接」打一发全信封 /status 并给出耗时。
 *  - 凭据：当前宿主的设备 ID、密钥标识、凭据到期时间；重新配对只影响当前条
 *    （尽力吊销本机凭据 → 删该条与它的缓存 → 回配对页重扫；其它宿主不动）。
 *  - 外观：跟随系统 / 浅色 / 深色。通知：完成与待处理提醒开关。
 *  - 语言（跟随系统 / 中文 / English）、语音输入（自动 / 电脑 / 手机）、全局审批弹窗开关（1.0.6）。
 *  - 工具：自动化、宿主设置、模型渠道、接口控制台、网页版、工作区与 Git、
 *    插件管理（含自更新）、协议自检（官方测试向量）。
 *  - 关于：版本号、协议版本、契约来源与设计参考声明。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import bundleManager from '@ohos.bundle.bundleManager';
import { ApiClient } from '../common/ApiClient';
import { ApiError, ConnectCandidate, ConnectionInfo, DeviceIdentity, HostSession } from '../common/Models';
import {
  getSetting, listHostSessions, loadHostSession, loadOrCreateDeviceIdentity, putSetting, removeHostSession,
  saveHostSession, setCurrentHost
} from '../common/Store';
import { clearHostCache } from '../common/ChatCache';
import { runE2eeSelfTest, SelfTestStep } from '../common/E2eeSelfTest';
import { loadAndApplyLanguage, loadAndApplyTheme, saveLanguage, saveTheme } from '../common/Theme';
import { LANG_EN, LANG_SYSTEM, LANG_ZH, T, TF } from '../common/I18n';
import { invalidateVoiceCaps, SETTING_VOICE_MODE, VOICE_AUTO, VOICE_HOST, VOICE_PHONE } from '../common/Voice';
import { SETTING_GLOBAL_APPROVAL } from '../common/ApprovalHub';
import { isNotifyEnabled, setNotifyEnabled } from '../common/Notifier';
import { FontSize, Radius, Size, Space, THEME_DARK, THEME_LIGHT, THEME_SYSTEM } from '../common/Design';
import { copyText, formatTime } from '../common/Util';
import { NavDrawerOverlay, NavMenuButton } from '../components/NavDrawer';

interface KeyedCandidate {
  candidate: ConnectCandidate;
  index: number;
  key: string;
}

interface ThemeChoice {
  mode: string;
  label: string;
}

@Entry
@Component
struct SettingsPage {
  @State showDrawer: boolean = false;
  @State host: HostSession | null = null;
  @State hosts: HostSession[] = [];
  @State identity: DeviceIdentity | null = null;
  @State themeMode: string = THEME_SYSTEM;
  @State notifyOn: boolean = true;
  @State selfTestLines: string[] = [];
  @State pingText: string = '';
  @State busy: boolean = false;
  @State versionText: string = '';
  @State voiceMode: string = VOICE_AUTO;
  @State langMode: string = LANG_SYSTEM;
  @State globalApproval: boolean = true;
  private client: ApiClient | null = null;
  private shown: boolean = false;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const ctx = this.ctx();
    try {
      const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      this.versionText = `${info.versionName}（${info.versionCode}）`;
    } catch (e) {
      this.versionText = T('unknown');
    }
    this.themeMode = await loadAndApplyTheme(ctx);
    this.notifyOn = await isNotifyEnabled(ctx);
    this.voiceMode = await getSetting(ctx, SETTING_VOICE_MODE, VOICE_AUTO);
    this.langMode = await loadAndApplyLanguage(ctx);
    this.globalApproval = (await getSetting(ctx, SETTING_GLOBAL_APPROVAL, '1')) === '1';
    this.identity = await loadOrCreateDeviceIdentity(ctx, T('device_name_harmonyos_phone'));
    await this.reloadHosts();
  }

  onPageShow(): void {
    // 从配对页/子页回来时当前宿主可能已变（配对了另一台）：重读列表与当前条。
    if (this.shown) {
      void this.reloadHosts();
    }
    this.shown = true;
  }

  /** 重读宿主列表与当前宿主，并按当前宿主重建 client。 */
  private async reloadHosts(): Promise<void> {
    const ctx = this.ctx();
    const prevId: string = this.host ? this.host.instanceId : '';
    this.hosts = await listHostSessions(ctx);
    this.host = await loadHostSession(ctx);
    if (!this.host || this.host.instanceId !== prevId) {
      this.pingText = '';
    }
    await this.rebuildClient();
  }

  private hostLabel(h: HostSession): string {
    return h.hostName ? h.hostName : T('unnamed_computer');
  }

  /** 点选切换当前宿主；本页的连接/地址/凭据组随即跟随新当前条。 */
  async switchHost(h: HostSession): Promise<void> {
    if (this.host && this.host.instanceId === h.instanceId) {
      return;
    }
    const ok: boolean = await setCurrentHost(this.ctx(), h.instanceId);
    if (!ok) {
      promptAction.showToast({ message: T('this_computer_is_no_longer_in_the') });
      await this.reloadHosts();
      return;
    }
    await this.reloadHosts();
    promptAction.showToast({ message: TF('switched_to', this.hostLabel(h)) });
  }

  /** 删除一条宿主：二次确认，只删该条凭据与它的本地缓存。 */
  async deleteHost(h: HostSession): Promise<void> {
    const isCurrent: boolean = this.host !== null && this.host.instanceId === h.instanceId;
    const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
      title: T('remove_this_computer'),
      message: TF('delete_the_pairing_credential_and', this.hostLabel(h)) +
        (isCurrent ? T('its_the_current_computer_after') :
          T('other_paired_computers_are_not')) +
        T('to_connect_to_this_computer_again'),
      buttons: [
        { text: T('cancel'), color: '#7A7D83' },
        { text: T('delete'), color: '#B3261E' }
      ]
    });
    if (res.index !== 1) {
      return;
    }
    const ctx = this.ctx();
    const next: HostSession | null = await removeHostSession(ctx, h.instanceId);
    clearHostCache(ctx, h.instanceId);
    if (!next) {
      router.clear();
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    await this.reloadHosts();
    promptAction.showToast({
      message: isCurrent ? TF('deleted_switched_to', this.hostLabel(h), this.hostLabel(next)) :
        TF('deleted_2', this.hostLabel(h))
    });
  }

  private candidates(): KeyedCandidate[] {
    const out: KeyedCandidate[] = [];
    if (!this.host) {
      return out;
    }
    for (let i = 0; i < this.host.candidates.length; i++) {
      const c: ConnectCandidate = this.host.candidates[i];
      const k: KeyedCandidate = { candidate: c, index: i, key: `${i}:${c.url}` };
      out.push(k);
    }
    return out;
  }

  private activeIndex(): number {
    return this.host ? this.host.activeCandidate : -1;
  }

  async setActive(index: number): Promise<void> {
    if (!this.host) {
      return;
    }
    const s: HostSession = this.host;
    s.activeCandidate = index;
    await saveHostSession(this.ctx(), s);
    this.host = await loadHostSession(this.ctx());
    await this.rebuildClient();
    promptAction.showToast({ message: T('set_as_preferred_address') });
  }

  private async rebuildClient(): Promise<void> {
    const ctx = this.ctx();
    if (this.host && this.identity) {
      this.client = new ApiClient(ctx, this.host, this.identity, (s: HostSession) => {
        void saveHostSession(ctx, s);
        if (this.host && this.host.instanceId === s.instanceId) {
          this.host = s;
        }
      });
    } else {
      this.client = null;
    }
  }

  /** 用宿主当前公布的地址刷新候选：局域网/直连在前、中转在后，去重；当前首选保持不变。 */
  async refreshCandidates(): Promise<void> {
    if (!this.client || !this.host || this.busy) {
      return;
    }
    this.busy = true;
    try {
      const info: ConnectionInfo = await this.client.getConnectionInfo();
      const s: HostSession = this.host;
      const current: string = s.candidates.length > 0 ? s.candidates[s.activeCandidate].url : '';
      const out: ConnectCandidate[] = [];
      const seen: Set<string> = new Set<string>();
      const push = (url: string | undefined, kind: string): void => {
        if (typeof url !== 'string') {
          return;
        }
        let u: string = url.trim();
        while (u.endsWith('/')) {
          u = u.substring(0, u.length - 1);
        }
        if (!u || seen.has(u)) {
          return;
        }
        seen.add(u);
        const c: ConnectCandidate = { url: u, kind: kind === 'relay' ? 'relay' : 'lan' };
        out.push(c);
      };
      if (Array.isArray(info.lanUrls)) {
        for (const u of info.lanUrls) {
          push(u, 'lan');
        }
      }
      push(info.directUrl, 'lan');
      push(info.cloudflareUrl, 'lan');
      if (Array.isArray(info.relayUrls)) {
        for (const u of info.relayUrls) {
          push(u, 'relay');
        }
      }
      push(info.relayUrl, 'relay');
      // 宿主没报的旧地址（比如用户手里那条中转）保留在最后，不丢能用的路
      for (const c of s.candidates) {
        push(c.url, c.kind);
      }
      let active: number = 0;
      for (let i = 0; i < out.length; i++) {
        if (out[i].url === current) {
          active = i;
        }
      }
      s.candidates = out;
      s.activeCandidate = active;
      await saveHostSession(this.ctx(), s);
      this.host = await loadHostSession(this.ctx());
      await this.rebuildClient();
      promptAction.showToast({ message: TF('updated_addresses', out.length) });
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('couldn_t_refresh_addresses') });
    } finally {
      this.busy = false;
    }
  }

  async ping(): Promise<void> {
    if (!this.client) {
      return;
    }
    this.pingText = T('testing');
    const t0: number = Date.now();
    try {
      await this.client.getStatus();
      const url: string = this.host && this.host.candidates.length > 0 ?
        this.host.candidates[this.host.activeCandidate].url : '';
      this.pingText = TF('connection_ok_ms', Date.now() - t0, url);
    } catch (e) {
      this.pingText = e instanceof ApiError ? e.userText() : (T('connection_failed_2') + (e as Error).message);
    }
  }

  async runSelfTest(): Promise<void> {
    this.selfTestLines = [T('running_self_test')];
    try {
      const steps: SelfTestStep[] = await runE2eeSelfTest();
      const lines: string[] = steps.map((s: SelfTestStep) => s.ok ? TF('passed_2', s.name) : TF('failed_4', s.name, s.detail));
      const bad: SelfTestStep | undefined = steps.find((s: SelfTestStep) => !s.ok);
      if (bad) {
        lines.push(T('actual_value_of_the_first_failure') + bad.detail);
      }
      this.selfTestLines = lines;
    } catch (e) {
      this.selfTestLines = [T('self_test_error_2') + (e as Error).message];
    }
  }

  async repair(): Promise<void> {
    if (!this.host) {
      return;
    }
    const target: HostSession = this.host;
    const others: number = this.hosts.length - 1;
    const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
      title: T('pair_this_computer_again'),
      message: TF('this_disconnects_from_and_clears_its', this.hostLabel(target)) +
        (others > 0 ? TF('the_other_paired_computers_are_not', others) : ''),
      buttons: [
        { text: T('cancel'), color: '#7A7D83' },
        { text: T('pair_again'), color: '#B3261E' }
      ]
    });
    if (res.index !== 1) {
      return;
    }
    if (this.client) {
      try {
        // 尽力而为：让电脑侧也吊销本机凭据；失败不挡本地清除
        await this.client.revokeCredential();
      } catch (e) {
        // 忽略
      }
    }
    const ctx = this.ctx();
    // 只删当前这一条与其缓存；还有剩余宿主时当前指针已切过去，
    // 配对页重扫成功后这台会重新加入列表并设为当前。
    const next: HostSession | null = await removeHostSession(ctx, target.instanceId);
    clearHostCache(ctx, target.instanceId);
    if (!next) {
      router.clear();
      router.replaceUrl({ url: 'pages/PairPage' });
    } else {
      router.pushUrl({ url: 'pages/PairPage' });
    }
  }

  private voiceChoices(): ThemeChoice[] {
    const a: ThemeChoice = { mode: VOICE_AUTO, label: T('auto') };
    const b: ThemeChoice = { mode: VOICE_HOST, label: T('computer_recognition') };
    const c: ThemeChoice = { mode: VOICE_PHONE, label: T('phone_recognition') };
    return [a, b, c];
  }

  private langChoices(): ThemeChoice[] {
    const a: ThemeChoice = { mode: LANG_SYSTEM, label: T('follow_system') };
    const b: ThemeChoice = { mode: LANG_ZH, label: T('chinese') };
    const c: ThemeChoice = { mode: LANG_EN, label: 'English' };
    return [a, b, c];
  }

  private voiceHint(): string {
    if (this.voiceMode === VOICE_HOST) {
      return T('recordings_go_to_dsh_on_the_computer');
    }
    if (this.voiceMode === VOICE_PHONE) {
      return T('use_the_phones_own_speech');
    }
    return T('use_the_computer_when_it_supports');
  }

  /** 切换界面语言：重新装配资源后重建页面栈，让已打开的页面也换成新语言。 */
  async changeLanguage(lang: string): Promise<void> {
    if (lang === this.langMode) {
      return;
    }
    this.langMode = lang;
    await saveLanguage(this.ctx(), lang);
    try {
      router.clear();
      await router.replaceUrl({ url: 'pages/HomePage' });
      await router.pushUrl({ url: 'pages/SettingsPage' });
    } catch (e) {
      promptAction.showToast({ message: T('language_switched_some_pages_update') });
    }
  }

  private pick(kind: string, mode: string): void {
    if (kind === 'lang') {
      void this.changeLanguage(mode);
    } else {
      this.voiceMode = mode;
      invalidateVoiceCaps();
      void putSetting(this.ctx(), SETTING_VOICE_MODE, mode);
    }
  }

  /** 两组单选（语言 / 语音）。在 Builder 里直接读状态，切换后才会刷新。 */
  @Builder
  choiceRow(kind: string) {
    Row() {
      ForEach(kind === 'lang' ? this.langChoices() : this.voiceChoices(), (t: ThemeChoice) => {
        Text(t.label)
          .fontSize(FontSize.COMPACT)
          .fontColor((kind === 'lang' ? this.langMode : this.voiceMode) === t.mode ?
            $r('app.color.text_on_accent') : $r('app.color.text_primary'))
          .backgroundColor((kind === 'lang' ? this.langMode : this.voiceMode) === t.mode ?
            $r('app.color.accent') : $r('app.color.field'))
          .borderRadius(Radius.CHIP)
          .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
          .margin({ right: Space.S })
          .onClick(() => {
            this.pick(kind, t.mode);
          })
      }, (t: ThemeChoice) => `${kind}:${t.mode}:${kind === 'lang' ? this.langMode : this.voiceMode}`)
    }
    .width('100%')
    .height(Size.ROW_STD)
    .padding({ left: Space.M, right: Space.M })
  }

  private themeChoices(): ThemeChoice[] {
    const a: ThemeChoice = { mode: THEME_SYSTEM, label: T('follow_system') };
    const b: ThemeChoice = { mode: THEME_LIGHT, label: T('light') };
    const c: ThemeChoice = { mode: THEME_DARK, label: T('dark') };
    return [a, b, c];
  }

  @Builder
  sectionTitle(title: string) {
    Text(title)
      .fontSize(FontSize.SECTION)
      .fontColor($r('app.color.section_text'))
      .width('100%')
      .padding({ left: Space.PAGE + Space.XS, top: Space.SECTION, bottom: Space.XS })
  }

  @Builder
  infoRow(label: string, value: string, copyable: boolean) {
    Row() {
      Text(label)
        .fontSize(FontSize.ROW)
        .fontColor($r('app.color.text_primary'))
      Text(value)
        .fontSize(FontSize.COMPACT)
        .fontColor($r('app.color.text_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .textAlign(TextAlign.End)
        .layoutWeight(1)
        .margin({ left: Space.M })
    }
    .width('100%')
    .height(Size.ROW)
    .padding({ left: Space.M, right: Space.M })
    .onClick(() => {
      if (copyable && value) {
        copyText(value, TF('copied_2', label));
      }
    })
  }

  @Builder
  actionRow(label: string, danger: boolean, action: () => void) {
    Row() {
      Text(label)
        .fontSize(FontSize.ROW)
        .fontColor(danger ? $r('app.color.danger') : $r('app.color.text_primary'))
        .layoutWeight(1)
      Text('›')
        .fontSize(FontSize.ROW)
        .fontColor($r('app.color.text_tertiary'))
    }
    .width('100%')
    .height(Size.ROW)
    .padding({ left: Space.M, right: Space.M })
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
        Text(T('settings_2'))
          .fontSize(FontSize.HEADER)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
      }
      .width('100%')
      .height(Size.HEADER)
      .padding({ left: Space.XS, right: Space.S })

      Scroll() {
        Column() {
          // 已配对的电脑（多宿主切换）
          this.sectionTitle(T('paired_computers'))
          Column() {
            ForEach(this.hosts, (h: HostSession) => {
              Row() {
                Row() {
                  Text(this.host && this.host.instanceId === h.instanceId ? '◉' : '○')
                    .fontSize(FontSize.ROW)
                    .fontColor(this.host && this.host.instanceId === h.instanceId ?
                      $r('app.color.accent') : $r('app.color.text_tertiary'))
                    .width(24)
                  Column() {
                    Text(this.hostLabel(h))
                      .fontSize(FontSize.ROW)
                      .fontColor($r('app.color.text_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(h.hostPlatform ? h.hostPlatform : h.instanceId)
                      .fontSize(FontSize.CAPTION)
                      .fontColor($r('app.color.text_tertiary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  if (this.host && this.host.instanceId === h.instanceId) {
                    Text(T('current'))
                      .fontSize(FontSize.MICRO)
                      .fontColor($r('app.color.accent'))
                      .backgroundColor($r('app.color.accent_surface'))
                      .borderRadius(Radius.BADGE)
                      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                      .margin({ right: Space.S })
                  }
                }
                .layoutWeight(1)
                .height('100%')
                .onClick(() => {
                  void this.switchHost(h);
                })
                Text(T('delete'))
                  .fontSize(FontSize.COMPACT)
                  .fontColor($r('app.color.danger'))
                  .padding({ left: Space.S, right: Space.XS, top: Space.S, bottom: Space.S })
                  .onClick(() => {
                    void this.deleteHost(h);
                  })
              }
              .width('100%')
              .height(Size.ROW_STD)
              .padding({ left: Space.M, right: Space.M })
            }, (h: HostSession) => h.instanceId)
            if (this.hosts.length > 0) {
              Divider().color($r('app.color.divider')).margin({ left: Space.M })
            }
            this.actionRow(T('pair_another_computer'), false, () => {
              router.pushUrl({ url: 'pages/PairPage' });
            })
          }
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .border({ width: 1, color: $r('app.color.card_border') })
          .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
          .margin({ left: Space.PAGE, right: Space.PAGE })

          // 当前连接
          this.sectionTitle(T('current_connection'))
          Column() {
            this.infoRow(T('computer'), this.host ? (this.host.hostName ? this.host.hostName : T('untitled_2')) : T('not_paired'), false)
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.infoRow(T('instance_id'), this.host ? this.host.instanceId : '', true)
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.infoRow(T('system'), this.host && this.host.hostPlatform ? this.host.hostPlatform : '—', false)
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('test_connection'), false, () => {
              void this.ping();
            })
            if (this.pingText) {
              Text(this.pingText)
                .fontSize(FontSize.SECTION)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .padding({ left: Space.M, right: Space.M, bottom: Space.S })
            }
          }
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .border({ width: 1, color: $r('app.color.card_border') })
          .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
          .margin({ left: Space.PAGE, right: Space.PAGE })

          this.sectionTitle(T('service_addresses_tap_to_set'))
          Column() {
            ForEach(this.candidates(), (k: KeyedCandidate) => {
              Row() {
                Text(k.index === this.activeIndex() ? '◉' : '○')
                  .fontSize(FontSize.ROW)
                  .fontColor(k.index === this.activeIndex() ? $r('app.color.accent') : $r('app.color.text_tertiary'))
                  .width(24)
                Column() {
                  Text(k.candidate.url)
                    .fontSize(FontSize.COMPACT)
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(k.candidate.kind === 'relay' ? T('relay_forwards_ciphertext_only') : T('lan_direct'))
                    .fontSize(FontSize.CAPTION)
                    .fontColor($r('app.color.text_tertiary'))
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
              }
              .width('100%')
              .height(Size.ROW_STD)
              .padding({ left: Space.M, right: Space.M })
              .onClick(() => {
                void this.setActive(k.index);
              })
            }, (k: KeyedCandidate) => k.key)
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(this.busy ? T('refreshing') : T('refresh_addresses_from_the_computer'), false, () => {
              void this.refreshCandidates();
            })
          }
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .border({ width: 1, color: $r('app.color.card_border') })
          .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
          .margin({ left: Space.PAGE, right: Space.PAGE })

          // 凭据
          this.sectionTitle(T('credentials'))
          Column() {
            this.infoRow(T('device_id'), this.host ? this.host.deviceId : '', true)
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.infoRow(T('key_id'), this.identity ? this.identity.keyId : '', true)
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.infoRow(T('credential_expires'), this.host && this.host.credentialExpiresAt ?
              formatTime(this.host.credentialExpiresAt) : '—', false)
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('pair_this_computer_again'), true, () => {
              void this.repair();
            })
          }
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .border({ width: 1, color: $r('app.color.card_border') })
          .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
          .margin({ left: Space.PAGE, right: Space.PAGE })

          // 外观与通知
          this.sectionTitle(T('appearance_and_notifications'))
          Column() {
            Row() {
              ForEach(this.themeChoices(), (t: ThemeChoice) => {
                Text(t.label)
                  .fontSize(FontSize.COMPACT)
                  .fontColor(this.themeMode === t.mode ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
                  .backgroundColor(this.themeMode === t.mode ? $r('app.color.accent') : $r('app.color.field'))
                  .borderRadius(Radius.CHIP)
                  .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                  .margin({ right: Space.S })
                  .onClick(() => {
                    this.themeMode = t.mode;
                    void saveTheme(this.ctx(), t.mode);
                  })
              }, (t: ThemeChoice) => t.mode)
            }
            .width('100%')
            .height(Size.ROW_STD)
            .padding({ left: Space.M, right: Space.M })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            Row() {
              Column() {
                Text(T('finished_and_pending_alerts'))
                  .fontSize(FontSize.ROW)
                  .fontColor($r('app.color.text_primary'))
                Text(T('local_notifications_while_the_app'))
                  .fontSize(FontSize.CAPTION)
                  .fontColor($r('app.color.text_tertiary'))
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              Toggle({ type: ToggleType.Switch, isOn: this.notifyOn })
                .selectedColor($r('app.color.accent'))
                .onChange((on: boolean) => {
                  this.notifyOn = on;
                  void setNotifyEnabled(this.ctx(), on);
                })
            }
            .width('100%')
            .height(Size.ROW_DOUBLE)
            .padding({ left: Space.M, right: Space.M })
          }
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .border({ width: 1, color: $r('app.color.card_border') })
          .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
          .margin({ left: Space.PAGE, right: Space.PAGE })

          // 语言、语音与审批（1.0.6）
          this.sectionTitle(T('language'))
          Column() {
            this.choiceRow('lang')
          }
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .border({ width: 1, color: $r('app.color.card_border') })
          .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
          .margin({ left: Space.PAGE, right: Space.PAGE })

          this.sectionTitle(T('voice_input'))
          Column() {
            this.choiceRow('voice')
            Text(this.voiceHint())
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .padding({ left: Space.M, right: Space.M, bottom: Space.S })
          }
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .border({ width: 1, color: $r('app.color.card_border') })
          .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
          .margin({ left: Space.PAGE, right: Space.PAGE })

          this.sectionTitle(T('approval'))
          Column() {
            Row() {
              Column() {
                Text(T('global_approval_popup'))
                  .fontSize(FontSize.ROW)
                  .fontColor($r('app.color.text_primary'))
                Text(T('while_the_app_is_in_the_foreground'))
                  .fontSize(FontSize.CAPTION)
                  .fontColor($r('app.color.text_tertiary'))
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              Toggle({ type: ToggleType.Switch, isOn: this.globalApproval })
                .selectedColor($r('app.color.accent'))
                .onChange((on: boolean) => {
                  this.globalApproval = on;
                  void putSetting(this.ctx(), SETTING_GLOBAL_APPROVAL, on ? '1' : '0');
                })
            }
            .width('100%')
            .height(Size.ROW_DOUBLE)
            .padding({ left: Space.M, right: Space.M })
          }
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .border({ width: 1, color: $r('app.color.card_border') })
          .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
          .margin({ left: Space.PAGE, right: Space.PAGE })

          // 消息通道与服务器扩展（1.0.6）
          this.sectionTitle(T('message_channels_and_server'))
          Column() {
            this.actionRow(T('message_channels_wecom_feishu_wechat_2'), false, () => {
              router.pushUrl({ url: 'pages/MsgChannelsPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('qq_bot'), false, () => {
              router.pushUrl({ url: 'pages/QqBotPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('credential_vault'), false, () => {
              router.pushUrl({ url: 'pages/CredentialsPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('connectors_github_gmail_cloud_drives'), false, () => {
              router.pushUrl({ url: 'pages/ConnectorsPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('terminal_over_the_dsh_encrypted'), false, () => {
              router.pushUrl({ url: 'pages/TerminalPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('server_browser'), false, () => {
              router.pushUrl({ url: 'pages/ServerBrowserPage' });
            })
          }
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .border({ width: 1, color: $r('app.color.card_border') })
          .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
          .margin({ left: Space.PAGE, right: Space.PAGE })

          // 工具
          this.sectionTitle(T('tools'))
          Column() {
            this.actionRow(T('automation_schedules'), false, () => {
              router.pushUrl({ url: 'pages/AutomationPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('host_settings_dsh_on_the_computer'), false, () => {
              router.pushUrl({ url: 'pages/HostSettingsPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('ag_settings_row'), false, () => {
              router.pushUrl({ url: 'pages/AgentsPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('model_channels_and_default_model'), false, () => {
              router.pushUrl({ url: 'pages/ChannelsPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('api_console_host_api_debugging'), false, () => {
              router.pushUrl({ url: 'pages/ApiConsolePage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('computer_web_ui_browser'), false, () => {
              router.pushUrl({ url: 'pages/HostWebPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('workspaces_and_git'), false, () => {
              router.pushUrl({ url: 'pages/WorkspacesPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('plugin_management_self_update'), false, () => {
              router.pushUrl({ url: 'pages/PluginsPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('sync_skills_presets'), false, () => {
              router.pushUrl({ url: 'pages/SkillsPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('sync_mcp_servers'), false, () => {
              router.pushUrl({ url: 'pages/McpPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('sync_extensions'), false, () => {
              router.pushUrl({ url: 'pages/ExtensionsPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('sync_favorites_offline'), false, () => {
              router.pushUrl({ url: 'pages/FavoritesPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('sync_device_sync'), false, () => {
              router.pushUrl({ url: 'pages/DeviceSyncPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('protocol_self_test_official_test'), false, () => {
              void this.runSelfTest();
            })
            if (this.selfTestLines.length > 0) {
              Column() {
                ForEach(this.selfTestLines, (line: string) => {
                  Text(line)
                    .fontSize(FontSize.SECTION)
                    .fontColor(line.startsWith('✗') ? $r('app.color.danger') :
                      $r('app.color.text_secondary'))
                    .width('100%')
                    .margin({ top: 2 })
                }, (line: string) => line)
              }
              .padding({ left: Space.M, right: Space.M, bottom: Space.S })
            }
          }
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .border({ width: 1, color: $r('app.color.card_border') })
          .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
          .margin({ left: Space.PAGE, right: Space.PAGE })

          // 关于
          this.sectionTitle(T('about'))
          Column() {
            this.actionRow(T('about_project_page_github_star'), false, () => {
              router.pushUrl({ url: 'pages/AboutPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow(T('wg_entry'), false, () => {
              router.pushUrl({ url: 'pages/WelcomeGuidePage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.infoRow(T('version'), this.versionText, false)
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.infoRow(T('protocol'), T('dsh_mobile_v2_end_to_end_encrypted'), false)
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            Text(T('the_backend_follows_the_mobile_api') +
              T('stlin256_dsh_harmony_agpl_3_0_s'))
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_tertiary'))
              .padding(Space.M)
          }
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .border({ width: 1, color: $r('app.color.card_border') })
          .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
          .margin({ left: Space.PAGE, right: Space.PAGE, bottom: Space.XXL })
        }
        .width('100%')
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
      NavDrawerOverlay({ current: 'pages/SettingsPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
