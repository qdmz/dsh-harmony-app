/**
 * 设置页（纵向分组，系统返回先关二级内容再退页）。
 *
 *  - 连接：电脑名、实例 ID、当前地址；候选地址列表（点选切换首选），从宿主 /connection-info 刷新候选；
 *    「测试连接」打一发全信封 /status 并给出耗时。
 *  - 凭据：设备 ID、密钥标识、凭据到期时间；重新配对（尽力吊销本机凭据 → 清本地会话与缓存 → 回配对页）。
 *  - 外观：跟随系统 / 浅色 / 深色。通知：完成与待处理提醒开关。
 *  - 工具：协议自检（官方测试向量）、自动化（定时任务）、宿主插件清单。
 *  - 关于：版本号、协议版本、契约来源与设计参考声明。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import bundleManager from '@ohos.bundle.bundleManager';
import { ApiClient } from '../common/ApiClient';
import { ApiError, ConnectCandidate, ConnectionInfo, DeviceIdentity, HostSession } from '../common/Models';
import { clearHostSession, loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { clearAllCache } from '../common/ChatCache';
import { runE2eeSelfTest, SelfTestStep } from '../common/E2eeSelfTest';
import { loadAndApplyTheme, saveTheme } from '../common/Theme';
import { isNotifyEnabled, setNotifyEnabled } from '../common/Notifier';
import { FontSize, Radius, Size, Space, THEME_DARK, THEME_LIGHT, THEME_SYSTEM } from '../common/Design';
import { copyText, formatTime } from '../common/Util';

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
  @State host: HostSession | null = null;
  @State identity: DeviceIdentity | null = null;
  @State themeMode: string = THEME_SYSTEM;
  @State notifyOn: boolean = true;
  @State selfTestLines: string[] = [];
  @State pingText: string = '';
  @State busy: boolean = false;
  @State versionText: string = '';
  private client: ApiClient | null = null;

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
      this.versionText = '未知';
    }
    this.themeMode = await loadAndApplyTheme(ctx);
    this.notifyOn = await isNotifyEnabled(ctx);
    const session: HostSession | null = await loadHostSession(ctx);
    const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, 'HarmonyOS 手机');
    this.identity = identity;
    this.host = session;
    if (session) {
      this.client = new ApiClient(ctx, session, identity, (s: HostSession) => {
        void saveHostSession(ctx, s);
        this.host = s;
      });
    }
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
    promptAction.showToast({ message: '已设为首选地址' });
  }

  private async rebuildClient(): Promise<void> {
    const ctx = this.ctx();
    if (this.host && this.identity) {
      this.client = new ApiClient(ctx, this.host, this.identity, (s: HostSession) => {
        void saveHostSession(ctx, s);
        this.host = s;
      });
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
      promptAction.showToast({ message: `已更新，共 ${out.length} 条地址` });
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : '刷新地址失败' });
    } finally {
      this.busy = false;
    }
  }

  async ping(): Promise<void> {
    if (!this.client) {
      return;
    }
    this.pingText = '测试中…';
    const t0: number = Date.now();
    try {
      await this.client.getStatus();
      const url: string = this.host && this.host.candidates.length > 0 ?
        this.host.candidates[this.host.activeCandidate].url : '';
      this.pingText = `连接正常 · ${Date.now() - t0} ms · ${url}`;
    } catch (e) {
      this.pingText = e instanceof ApiError ? e.userText() : ('连接失败：' + (e as Error).message);
    }
  }

  async runSelfTest(): Promise<void> {
    this.selfTestLines = ['自检运行中…'];
    try {
      const steps: SelfTestStep[] = await runE2eeSelfTest();
      const lines: string[] = steps.map((s: SelfTestStep) => s.ok ? `通过 · ${s.name}` : `失败 · ${s.name}：${s.detail}`);
      const bad: SelfTestStep | undefined = steps.find((s: SelfTestStep) => !s.ok);
      if (bad) {
        lines.push('首个失败项的实际值：' + bad.detail);
      }
      this.selfTestLines = lines;
    } catch (e) {
      this.selfTestLines = ['自检异常：' + (e as Error).message];
    }
  }

  async repair(): Promise<void> {
    const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
      title: '重新配对',
      message: '会断开与这台电脑的连接，并清除本机的会话缓存。之后需要在电脑上重新扫码。',
      buttons: [
        { text: '取消', color: '#7A7D83' },
        { text: '重新配对', color: '#B3261E' }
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
    await clearHostSession(ctx);
    clearAllCache(ctx);
    router.clear();
    router.replaceUrl({ url: 'pages/PairPage' });
  }

  private themeChoices(): ThemeChoice[] {
    const a: ThemeChoice = { mode: THEME_SYSTEM, label: '跟随系统' };
    const b: ThemeChoice = { mode: THEME_LIGHT, label: '浅色' };
    const c: ThemeChoice = { mode: THEME_DARK, label: '深色' };
    return [a, b, c];
  }

  @Builder
  sectionTitle(title: string) {
    Text(title)
      .fontSize(FontSize.SECTION)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
      .padding({ left: Space.PAGE + Space.XS, top: Space.L, bottom: Space.XS })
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
        copyText(value, `${label}已复制`);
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
    Column() {
      Row() {
        Text('‹')
          .fontSize(28)
          .fontColor($r('app.color.text_primary'))
          .width(Size.ICON_HIT)
          .height(Size.ICON_HIT)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            router.back();
          })
        Text('设置')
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
          // 连接
          this.sectionTitle('连接')
          Column() {
            this.infoRow('电脑', this.host ? (this.host.hostName ? this.host.hostName : '未命名') : '未配对', false)
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.infoRow('实例 ID', this.host ? this.host.instanceId : '', true)
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.infoRow('系统', this.host && this.host.hostPlatform ? this.host.hostPlatform : '—', false)
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow('测试连接', false, () => {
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
          .margin({ left: Space.PAGE, right: Space.PAGE })

          this.sectionTitle('服务地址（点选设为首选）')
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
                  Text(k.candidate.kind === 'relay' ? '中转（只转发密文）' : '局域网 / 直连')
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
            this.actionRow(this.busy ? '正在刷新…' : '从电脑刷新地址列表', false, () => {
              void this.refreshCandidates();
            })
          }
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .margin({ left: Space.PAGE, right: Space.PAGE })

          // 凭据
          this.sectionTitle('凭据')
          Column() {
            this.infoRow('设备 ID', this.host ? this.host.deviceId : '', true)
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.infoRow('密钥标识', this.identity ? this.identity.keyId : '', true)
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.infoRow('凭据到期', this.host && this.host.credentialExpiresAt ?
              formatTime(this.host.credentialExpiresAt) : '—', false)
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow('重新配对', true, () => {
              void this.repair();
            })
          }
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .margin({ left: Space.PAGE, right: Space.PAGE })

          // 外观与通知
          this.sectionTitle('外观与通知')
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
                Text('完成与待处理提醒')
                  .fontSize(FontSize.ROW)
                  .fontColor($r('app.color.text_primary'))
                Text('App 在后台运行时通过本地通知提醒')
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
          .margin({ left: Space.PAGE, right: Space.PAGE })

          // 工具
          this.sectionTitle('工具')
          Column() {
            this.actionRow('自动化（定时任务）', false, () => {
              router.pushUrl({ url: 'pages/AutomationPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow('宿主设置（电脑上的 DSH）', false, () => {
              router.pushUrl({ url: 'pages/HostSettingsPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow('电脑网页版 / 浏览器', false, () => {
              router.pushUrl({ url: 'pages/HostWebPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow('工作区与 Git', false, () => {
              router.pushUrl({ url: 'pages/WorkspacesPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow('插件管理（安装 / 启停 / 市场）', false, () => {
              router.pushUrl({ url: 'pages/PluginsPage' });
            })
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.actionRow('协议自检（官方测试向量）', false, () => {
              void this.runSelfTest();
            })
            if (this.selfTestLines.length > 0) {
              Column() {
                ForEach(this.selfTestLines, (line: string) => {
                  Text(line)
                    .fontSize(FontSize.SECTION)
                    .fontColor(line.startsWith('失败') || line.startsWith('自检异常') ? $r('app.color.danger') :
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
          .margin({ left: Space.PAGE, right: Space.PAGE })

          // 关于
          this.sectionTitle('关于')
          Column() {
            this.infoRow('版本', this.versionText, false)
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            this.infoRow('协议', 'dsh-mobile v2（端到端加密信封）', false)
            Divider().color($r('app.color.divider')).margin({ left: Space.M })
            Text('后端接口按 WNLUO/dsh-mobile-plugin 的移动端接口契约实现；界面与交互参考了社区项 ' +
              'stlin256/DSH-Harmony（AGPL-3.0）的公开设计说明，代码、图标与截图均为本工程独立制作。')
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_tertiary'))
              .padding(Space.M)
          }
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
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
    .backgroundColor($r('app.color.bg_subtle'))
  }
}
