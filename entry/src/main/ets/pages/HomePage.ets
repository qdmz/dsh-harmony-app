/**
 * 概览（1.0.9 补齐，对齐安卓 HomeScreen）：宿主状态卡、宿主缺模块警告与修复步骤、
 * 今日四项指标（运行中 / 等你处理 / 今日 Token / 今日对话）、快捷入口网格、宿主切换。
 *
 * 接口（路径以安卓 core/Endpoints.kt 为准，统一带 API_PREFIX）：
 *  - GET /status（ApiClient.getStatus）：宿主名 / 系统 / 架构 / 插件版本 / capabilities
 *  - GET /plugins（ApiClient.getPlugins）：判断设置服务 / 配置写入 / 插件管理器是否被停用
 *  - GET /stats/overview?range=today（老宿主回落 range=1d）：今日 kpi
 *  - GET /monitor：运行中 / 等你处理计数
 * 与安卓的差异：无 App 自更新横幅（鸿蒙版没有自更新通道）；快捷入口 25 项——
 * 安卓 26 项里只有「协作群」在鸿蒙是会话列表内的拉群弹层、无独立页，不放假入口；
 * 「Agent 预设」与「技能」同落 SkillsPage。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient, API_PREFIX } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { ApiError, HostSession, PluginItem } from '../common/Models';
import { listHostSessions, setCurrentHost } from '../common/Store';
import { FontSize, Radius, Space } from '../common/Design';
import { CmdBox, InfoBanner, PageHeader, SectionTitle, StatusChip } from '../components/Ui';
import { T, TF } from '../common/I18n';
import { NAV_DRAWER_WIDTH, NAV_WIDE_BREAKPOINT, NavDrawerOverlay, consumeNavRelay } from '../components/NavDrawer';

interface LinkItem {
  glyph: string;
  label: string;
  url: string;
}

interface LinkRow {
  key: string;
  items: LinkItem[];
}

interface KpiCard {
  label: string;
  value: string;
  glyph: string;
}

/** 缺模块判定表：moduleName → 显示名（安卓 HomeScreen.KEY）。 */
function missingLabel(moduleName: string): string {
  if (moduleName === '@deepseek-ai/dsh-settings') {
    return T('ov_settings_service');
  }
  if (moduleName === '@deepseek-ai/dsh-config-editor') {
    return T('ov_config_writer');
  }
  if (moduleName === '@deepseek-ai/dsh-plugin-manager') {
    return T('ov_plugin_manager');
  }
  return '';
}

function strOf(o: Record<string, Object> | null, key: string): string {
  if (!o) {
    return '';
  }
  const v: Object | undefined = o[key];
  return typeof v === 'string' ? v as string : '';
}

function numOf(o: Record<string, Object> | null, key: string): number {
  if (!o) {
    return 0;
  }
  const v: Object | undefined = o[key];
  return typeof v === 'number' ? v as number : 0;
}

function objOf(o: Record<string, Object> | null, key: string): Record<string, Object> | null {
  if (!o) {
    return null;
  }
  const v: Object | undefined = o[key];
  return v !== undefined && v !== null && typeof v === 'object' && !Array.isArray(v) ?
    v as Record<string, Object> : null;
}

/** token 等大数：1,234 / 12.3K / 4.56M / 1.2B（安卓 formatCompact）。 */
function formatCompact(n: number): string {
  const a: number = Math.abs(n);
  if (a < 10000) {
    return String(Math.round(n));
  }
  if (a < 1000000) {
    return (n / 1000).toFixed(1) + 'K';
  }
  if (a < 1000000000) {
    return (n / 1000000).toFixed(2) + 'M';
  }
  return (n / 1000000000).toFixed(2) + 'B';
}

function osLabel(os: string): string {
  if (os === 'darwin') {
    return 'macOS';
  }
  if (os === 'win32') {
    return 'Windows';
  }
  if (os === 'linux') {
    return 'Linux';
  }
  return os;
}

@Entry
@Component
struct HomePage {
  @State showDrawer: boolean = false;
  @State wide: boolean = false;
  @State loading: boolean = true;
  @State online: boolean = false;
  @State hostTitle: string = '';
  @State hostSub: string = '';
  @State errorText: string = '';
  @State missing: string[] = [];
  @State headless: boolean = false;
  @State runningText: string = '—';
  @State pendingText: string = '—';
  @State tokensText: string = '—';
  @State chatsText: string = '—';
  @State hosts: HostSession[] = [];
  @State currentId: string = '';
  private client: ApiClient | null = null;
  private shown: boolean = false;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    await this.load();
  }

  onPageShow(): void {
    // 抽屉从深层页切页时先回到概览，由这里接力打开目标（见 NavDrawer.navigateTop）
    if (consumeNavRelay()) {
      this.shown = true;
      return;
    }
    // 从子页回来时当前宿主可能已切换（设备页 / 设置页）：重读并刷新。
    if (this.shown) {
      void this.load();
    }
    this.shown = true;
  }

  private async load(): Promise<void> {
    this.loading = true;
    this.client = await openClient(this.ctx());
    if (!this.client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    const client: ApiClient = this.client;
    this.hosts = await listHostSessions(this.ctx());
    this.currentId = client.host.instanceId;
    this.hostTitle = client.host.hostName ? client.host.hostName : T('ov_computer');
    this.errorText = '';
    this.online = false;

    // 宿主状态（失败只影响状态卡与错误条，其余数据照常尝试，安卓同口径）
    let status: Record<string, Object> | null = null;
    try {
      status = await client.getStatus();
      this.online = true;
      const name: string = strOf(status, 'name');
      if (name) {
        this.hostTitle = name;
      }
      const parts: string[] = [];
      const os: string = strOf(status, 'os');
      if (os) {
        parts.push(osLabel(os));
      }
      const arch: string = strOf(status, 'arch');
      if (arch) {
        parts.push(arch);
      }
      const ver: string = strOf(status, 'appVersion');
      if (ver) {
        parts.push(TF('ov_plugin_v', ver));
      }
      this.hostSub = parts.join(' · ');
      const caps: Object | undefined = status['capabilities'];
      this.headless = caps !== undefined && caps !== null;
    } catch (e) {
      this.errorText = e instanceof ApiError ? e.userText() : (e as Error).message;
      this.hostSub = '';
    }

    // 缺模块：三个关键模块被停用时给警告卡 + 修复步骤
    try {
      const plugins: PluginItem[] = await client.getPlugins();
      const miss: string[] = [];
      for (const p of plugins) {
        if (!p.enabled) {
          const label: string = missingLabel(p.moduleName);
          if (label && miss.indexOf(label) < 0) {
            miss.push(label);
          }
        }
      }
      this.missing = miss;
    } catch (e) {
      this.missing = [];
    }

    // 今日用量：range=today，老宿主不认时回落 1d（安卓同口径）
    try {
      let ov: Record<string, Object> | null = null;
      try {
        ov = await client.request<Record<string, Object>>('GET', API_PREFIX + '/stats/overview',
          { publicQuery: [['range', 'today']] });
      } catch (e) {
        ov = await client.request<Record<string, Object>>('GET', API_PREFIX + '/stats/overview',
          { publicQuery: [['range', '1d']] });
      }
      const inner: Record<string, Object> | null = objOf(ov, 'overview');
      const kpi: Record<string, Object> | null = objOf(inner ? inner : ov, 'kpi');
      if (kpi) {
        const tokens: number = numOf(kpi, 'uncachedInputTokens') + numOf(kpi, 'cacheReadTokens') +
          numOf(kpi, 'cacheWriteTokens') + numOf(kpi, 'outputTokens');
        this.tokensText = formatCompact(tokens);
        this.chatsText = String(Math.round(numOf(kpi, 'turns')));
      }
    } catch (e) {
      this.tokensText = '—';
      this.chatsText = '—';
    }

    // 运行中 / 等你处理（/monitor items）
    try {
      const mo: Record<string, Object> = await client.request<Record<string, Object>>(
        'GET', API_PREFIX + '/monitor');
      const items: Object | undefined = mo['items'];
      let running: number = 0;
      let pending: number = 0;
      if (Array.isArray(items)) {
        for (const it of items as Object[]) {
          if (it !== null && typeof it === 'object') {
            const row: Record<string, Object> = it as Record<string, Object>;
            if (row['running'] === true) {
              running++;
            }
            const pi: Object | undefined = row['pendingInteraction'];
            if (pi !== undefined && pi !== null) {
              pending++;
            }
          }
        }
      }
      this.runningText = String(running);
      this.pendingText = String(pending);
    } catch (e) {
      this.runningText = '—';
      this.pendingText = '—';
    }
    this.loading = false;
  }

  private async switchHost(h: HostSession): Promise<void> {
    if (h.instanceId === this.currentId) {
      return;
    }
    const ok: boolean = await setCurrentHost(this.ctx(), h.instanceId);
    if (!ok) {
      promptAction.showToast({ message: T('this_computer_is_no_longer_in_the') });
      return;
    }
    promptAction.showToast({
      message: TF('switched_to', h.hostName ? h.hostName : h.instanceId.substring(0, 12))
    });
    await this.load();
  }

  private kpis(): KpiCard[] {
    const a: KpiCard = { label: T('running'), value: this.runningText, glyph: '▶' };
    const b: KpiCard = { label: T('ov_needs_you'), value: this.pendingText, glyph: '⚑' };
    const c: KpiCard = { label: T('ov_tokens_today'), value: this.tokensText, glyph: '◔' };
    const d: KpiCard = { label: T('ov_chats_today'), value: this.chatsText, glyph: '✎' };
    return [a, b, c, d];
  }

  /** 快捷入口（安卓 HomeScreen 顺序，映射到鸿蒙现有页；字形统一单色文本符号）。 */
  private links(): LinkItem[] {
    return [
      { glyph: '✎', label: T('session'), url: 'pages/SessionListPage' },
      { glyph: '▦', label: T('workspace'), url: 'pages/WorkspacesPage' },
      { glyph: '◎', label: T('ov_browser'), url: 'pages/BrowserPage' },
      { glyph: '▣', label: T('server_browser'), url: 'pages/ServerBrowserPage' },
      { glyph: '>_', label: T('terminal'), url: 'pages/TerminalPage' },
      { glyph: '⚑', label: T('credentials'), url: 'pages/CredentialsPage' },
      { glyph: '∞', label: T('connectors'), url: 'pages/ConnectorsPage' },
      { glyph: '✚', label: T('plugins'), url: 'pages/PluginsPage' },
      { glyph: '◉', label: T('model_channels'), url: 'pages/ChannelsPage' },
      { glyph: '✉', label: T('message_channels'), url: 'pages/MsgChannelsPage' },
      { glyph: '⌘', label: T('sync_mcp_servers'), url: 'pages/McpPage' },
      { glyph: '▤', label: T('sync_skills_short'), url: 'pages/SkillsPage' },
      { glyph: '◷', label: T('schedules'), url: 'pages/AutomationPage' },
      { glyph: '▩', label: T('host_settings'), url: 'pages/HostSettingsPage' },
      { glyph: '◔', label: T('ov_usage'), url: 'pages/StatsPage' },
      { glyph: '▧', label: T('sync_extensions'), url: 'pages/ExtensionsPage' },
      { glyph: '★', label: T('sync_favorites_short'), url: 'pages/FavoritesPage' },
      { glyph: '▨', label: T('nav_artifacts'), url: 'pages/ArtifactsPage' },
      { glyph: '◈', label: T('ag_agent_management'), url: 'pages/AgentsPage' },
      { glyph: '⇄', label: T('sync_device_sync'), url: 'pages/DeviceSyncPage' },
      { glyph: '✂', label: T('ov_clip'), url: 'pages/ClipHelpPage' },
      { glyph: '{}', label: T('api_console'), url: 'pages/ApiConsolePage' },
      { glyph: '▭', label: T('ov_devices'), url: 'pages/DevicesPage' },
      { glyph: '◇', label: T('ov_presets'), url: 'pages/SkillsPage' },
      { glyph: '⚙', label: T('settings_2'), url: 'pages/SettingsPage' }
    ];
  }

  private linkRows(): LinkRow[] {
    const all: LinkItem[] = this.links();
    const rows: LinkRow[] = [];
    for (let i = 0; i < all.length; i += 4) {
      const items: LinkItem[] = all.slice(i, i + 4);
      while (items.length < 4) {
        const pad: LinkItem = { glyph: '', label: '', url: '' };
        items.push(pad);
      }
      const row: LinkRow = { key: 'row-' + i, items: items };
      rows.push(row);
    }
    return rows;
  }

  private fixSteps(): string[] {
    return [T('ov_fix_1'), T('ov_fix_2'), T('ov_fix_3'), T('ov_fix_4'), T('ov_fix_5'), T('ov_fix_6')];
  }

  @Builder
  kpiCard(card: KpiCard) {
    Column() {
      Row() {
        Text(card.glyph)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .width(28)
          .height(28)
          .textAlign(TextAlign.Center)
          .borderRadius(Radius.COMPACT)
          .backgroundColor($r('app.color.accent_surface'))
        Text(card.label)
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: Space.S })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      Text(card.value)
        .fontSize(FontSize.H1)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .width('100%')
        .margin({ top: Space.S })
    }
    .alignItems(HorizontalAlign.Start)
    .layoutWeight(1)
    .padding(Space.M)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
  }

  build() {
    Stack() {
    Column() {
      PageHeader({
        showMenu: true, onMenu: () => { this.showDrawer = true; },
        title: T('overview'), subtitle: '', actionText: T('refresh'),
        onBack: () => {
          router.back();
        },
        onAction: () => {
          void this.load();
        }
      })
      Scroll() {
        Column() {
          // 宿主状态卡
          Row() {
            Text('▣')
              .fontSize(24)
              .fontColor($r('app.color.text_on_accent'))
              .width(52)
              .height(52)
              .textAlign(TextAlign.Center)
              .borderRadius(Radius.CONTROL)
              .backgroundColor($r('app.color.accent'))
            Column() {
              Text(this.hostTitle)
                .fontSize(FontSize.H2)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(this.hostSub ? this.hostSub : (this.loading ? T('connecting_2') : ''))
                .fontSize(FontSize.SECTION)
                .fontColor($r('app.color.text_secondary'))
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .margin({ top: Space.XS })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            .margin({ left: Space.M, right: Space.S })
            if (this.online) {
              StatusChip({ text: T('online'), tone: 'ok' })
            } else if (this.loading) {
              LoadingProgress().width(20).height(20).color($r('app.color.text_tertiary'))
            } else {
              StatusChip({ text: T('ov_offline'), tone: 'bad' })
            }
          }
          .width('100%')
          .padding(Space.L)
          .backgroundColor($r('app.color.accent_surface'))
          .borderRadius(Radius.GROUP)
          .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.S })

          if (this.errorText) {
            InfoBanner({
              text: this.errorText, tone: 'error', actionText: T('retry'),
              onAction: () => {
                void this.load();
              }
            })
          }

          // 切换电脑（安卓顶栏宿主菜单的等价物）+ 配对新电脑
          SectionTitle({ text: T('ov_switch_host') })
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.hosts, (h: HostSession) => {
              Text((h.instanceId === this.currentId ? '● ' : '○ ') +
                (h.hostName ? h.hostName : h.instanceId.substring(0, 12)))
                .fontSize(FontSize.COMPACT)
                .fontColor(h.instanceId === this.currentId ?
                  $r('app.color.text_on_accent') : $r('app.color.text_primary'))
                .backgroundColor(h.instanceId === this.currentId ?
                  $r('app.color.accent') : $r('app.color.field'))
                .borderRadius(Radius.CHIP)
                .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                .margin({ right: Space.S, bottom: Space.S })
                .onClick(() => {
                  void this.switchHost(h);
                })
            }, (h: HostSession) => h.instanceId)
            Text('＋ ' + T('ov_pair_new'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.accent'))
              .backgroundColor($r('app.color.accent_surface'))
              .borderRadius(Radius.CHIP)
              .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
              .margin({ right: Space.S, bottom: Space.S })
              .onClick(() => {
                router.pushUrl({ url: 'pages/PairPage' });
              })
          }
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE })

          // 缺模块警告 + 修复步骤（安卓 PROFILE_FIX_STEPS，命令给复制框）
          if (this.missing.length > 0) {
            Column() {
              Text(TF('ov_missing_host', this.missing.join(T('ov_missing_sep'))))
                .fontSize(FontSize.TITLE)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.warning'))
                .width('100%')
              Text((this.headless ? T('ov_headless_note') : '') + T('ov_missing_effect'))
                .fontSize(FontSize.COMPACT)
                .fontColor($r('app.color.text_primary'))
                .width('100%')
                .margin({ top: Space.S })
              Text(T('ov_fix_title'))
                .fontSize(FontSize.COMPACT)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.accent'))
                .width('100%')
                .margin({ top: Space.M })
              ForEach(this.fixSteps(), (step: string, i: number) => {
                Row() {
                  Text(String(i + 1))
                    .fontSize(FontSize.CAPTION)
                    .fontColor($r('app.color.accent'))
                    .width(20)
                    .height(20)
                    .textAlign(TextAlign.Center)
                    .borderRadius(10)
                    .backgroundColor($r('app.color.accent_surface'))
                    .margin({ right: Space.S, top: 1 })
                  Text(step)
                    .fontSize(FontSize.COMPACT)
                    .fontColor($r('app.color.text_primary'))
                    .layoutWeight(1)
                }
                .alignItems(VerticalAlign.Top)
                .width('100%')
                .margin({ top: Space.S })
              }, (step: string, i: number) => 'fix-' + i)
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(Space.L)
            .backgroundColor($r('app.color.warning_surface'))
            .borderRadius(Radius.GROUP)
            .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
            CmdBox({ cmd: 'npm i -g @deepseek-ai/dsh' })
            CmdBox({ cmd: 'dsh plugin --profile web add dsh-mobile-plugin' })
            CmdBox({
              cmd: 'dsh web --no-open --port 3080 --patch ~/.dsh/profiles/web/node_modules/dsh-mobile-plugin/cordis.patch.yml --patch ~/.dsh/profiles/web/node_modules/dsh-mobile-plugin/cordis.mobile-host.yml'
            })
          }

          // 今日指标
          SectionTitle({ text: T('ov_today') })
          Row() {
            this.kpiCard(this.kpis()[0])
            Blank().width(Space.S)
            this.kpiCard(this.kpis()[1])
          }
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE })
          Row() {
            this.kpiCard(this.kpis()[2])
            Blank().width(Space.S)
            this.kpiCard(this.kpis()[3])
          }
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE })
          .margin({ top: Space.S })

          // 快捷入口网格（4 列）
          SectionTitle({ text: T('ov_shortcuts') })
          Column() {
            ForEach(this.linkRows(), (row: LinkRow) => {
              Row() {
                ForEach(row.items, (l: LinkItem, li: number) => {
                  if (l.url) {
                  Column() {
                    Text(l.glyph)
                      .fontSize(18)
                      .fontColor($r('app.color.accent'))
                      .width(44)
                      .height(44)
                      .textAlign(TextAlign.Center)
                      .borderRadius(Radius.CONTROL)
                      .backgroundColor($r('app.color.accent_surface'))
                    Text(l.label)
                      .fontSize(FontSize.SECTION)
                      .fontColor($r('app.color.text_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .margin({ top: Space.S })
                  }
                  .layoutWeight(1)
                  .padding({ top: Space.S, bottom: Space.S })
                  .onClick(() => {
                    router.pushUrl({ url: l.url });
                  })
                  } else {
                    Blank().layoutWeight(1)
                  }
                }, (l: LinkItem, li: number) => l.url + l.label + li)
              }
              .width('100%')
            }, (row: LinkRow) => row.key)
          }
          .width('100%')
          .padding({ top: Space.S, bottom: Space.S })
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .border({ width: 1, color: $r('app.color.card_border') })
          .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
          .margin({ left: Space.PAGE, right: Space.PAGE })

          Text(T('ov_ai_note'))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.L, bottom: Space.XXL })
        }
        .width('100%')
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
    }
    .width(this.wide ? 'calc(100% - 288vp)' : '100%')
    .height('100%')
    .margin({ left: this.wide ? NAV_DRAWER_WIDTH : 0 })
    .onAreaChange((oldArea: Area, newArea: Area) => {
      this.wide = Number(newArea.width) >= NAV_WIDE_BREAKPOINT;
    })
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
      NavDrawerOverlay({ current: 'pages/HomePage', show: this.showDrawer || this.wide, permanent: this.wide, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
