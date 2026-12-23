/**
 * 左侧抽屉菜单（1.0.9 补齐）：分组与条目对齐安卓版 Root.kt drawerItems（工作 / 宿主管理 / 其它），
 * 另保留鸿蒙已有的文件、网页版、QQ 机器人、关于入口。图标为统一单色字标（圆角底 + 单字），
 * 不用彩色 emoji；语义与安卓 Material 图标对应（见每项注释）。
 *
 * 用法：顶层页面根 Stack 里放 NavDrawerOverlay({ current: 'pages/XxxPage', show: this.showDrawer,
 * onClose: () => { this.showDrawer = false; } })，页眉左上角 ☰ 置 showDrawer=true。
 * 宽屏（≥840vp）由页面把 show 恒置 true 并给内容留左侧 288vp（见 SessionListPage/HomePage 的
 * onAreaChange 处理），抽屉即常驻；窄屏为浮层 + 遮罩。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { T } from '../common/I18n';
import { loadHostSession } from '../common/Store';
import { HostSession } from '../common/Models';

export const NAV_DRAWER_WIDTH: number = 288;
export const NAV_WIDE_BREAKPOINT: number = 840;

class NavItem {
  glyphKey: string = '';
  labelKey: string = '';
  url: string = '';
  group: number = 0;
  tab: string = '';

  constructor(glyphKey: string, labelKey: string, url: string, group: number, tab: string = '') {
    this.glyphKey = glyphKey;
    this.labelKey = labelKey;
    this.url = url;
    this.group = group;
    this.tab = tab;
  }
}

/** 与安卓 drawerItems 同序；glyph 为单色字标。 */
const NAV_ITEMS: NavItem[] = [
  // 工作（安卓 group 0）
  new NavItem('nav_glyph_nav_overview', 'nav_overview', 'pages/HomePage', 0), // Dashboard
  new NavItem('nav_glyph_session', 'session', 'pages/SessionListPage', 0), // Forum
  new NavItem('nav_glyph_nav_groups', 'nav_groups', 'pages/AgentsPage', 0), // Groups（鸿蒙协作群在 Agent 管理页）
  new NavItem('nav_glyph_nav_workspaces_files', 'nav_workspaces_files', 'pages/WorkspacesPage', 0), // Folder
  new NavItem('nav_glyph_files_2', 'files_2', 'pages/FilesPage', 0),
  new NavItem('nav_glyph_sync_extensions', 'sync_extensions', 'pages/ExtensionsPage', 0), // Widgets
  new NavItem('nav_glyph_sync_favorites_short', 'sync_favorites_short', 'pages/FavoritesPage', 0), // Star
  new NavItem('nav_glyph_nav_artifacts', 'nav_artifacts', 'pages/ArtifactsPage', 0), // FolderOpen
  new NavItem('nav_glyph_nav_browser', 'nav_browser', 'pages/BrowserPage', 0), // Language
  new NavItem('nav_glyph_web_ui', 'web_ui', 'pages/HostWebPage', 0),
  new NavItem('nav_glyph_server_browser', 'server_browser', 'pages/ServerBrowserPage', 0), // Computer
  new NavItem('nav_glyph_terminal', 'terminal', 'pages/TerminalPage', 0), // Terminal
  new NavItem('nav_glyph_credentials', 'credentials', 'pages/CredentialsPage', 0), // Key
  new NavItem('nav_glyph_connectors', 'connectors', 'pages/ConnectorsPage', 0), // Link
  new NavItem('nav_glyph_schedules', 'schedules', 'pages/AutomationPage', 0), // Schedule
  // 宿主管理（安卓 group 1）
  new NavItem('A', 'ag_agent_management', 'pages/AgentsPage', 1), // SmartToy
  new NavItem('nav_glyph_nav_plugins', 'nav_plugins', 'pages/PluginsPage', 1), // Extension
  new NavItem('nav_glyph_nav_models_channels', 'nav_models_channels', 'pages/ChannelsPage', 1), // Hub
  new NavItem('nav_glyph_message_channels', 'message_channels', 'pages/MsgChannelsPage', 1), // Sms
  new NavItem('Q', 'nav_qq_bot', 'pages/QqBotPage', 1),
  new NavItem('M', 'sync_mcp_servers', 'pages/McpPage', 1), // Cable
  new NavItem('nav_glyph_sync_skills_short', 'sync_skills_short', 'pages/SkillsPage', 1, 'skills'), // AutoStories
  new NavItem('nav_glyph_nav_presets', 'nav_presets', 'pages/SkillsPage', 1, 'presets'), // Psychology
  new NavItem('nav_glyph_host_settings', 'host_settings', 'pages/HostSettingsPage', 1), // Tune
  // 其它（安卓 group 2）
  new NavItem('nav_glyph_nav_devices', 'nav_devices', 'pages/DevicesPage', 2), // Devices
  new NavItem('nav_glyph_nav_stats', 'nav_stats', 'pages/StatsPage', 2), // BarChart
  new NavItem('nav_glyph_api_console', 'api_console', 'pages/ApiConsolePage', 2), // DataObject
  new NavItem('nav_glyph_sync_device_sync', 'sync_device_sync', 'pages/DeviceSyncPage', 2), // QrCode2
  new NavItem('nav_glyph_nav_clip', 'nav_clip', 'pages/ClipHelpPage', 2), // ContentCut
  new NavItem('nav_glyph_nav_app_settings', 'nav_app_settings', 'pages/SettingsPage', 2), // Settings
  new NavItem('nav_glyph_about', 'about', 'pages/AboutPage', 2),
];

const GROUP_KEYS: string[] = ['nav_work', 'nav_host', 'nav_more'];

/** 抽屉面板本体（不含遮罩），宽屏常驻与窄屏浮层共用。 */
@Component
export struct NavDrawerPanel {
  @Prop current: string = '';
  @State hostName: string = '';
  onPick: () => void = () => {
  };

  async aboutToAppear(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    const session: HostSession | null = await loadHostSession(ctx);
    if (session) {
      this.hostName = session.hostName ? session.hostName : session.instanceId;
    }
  }

  @Builder
  groupTitle(group: number) {
    Text(T(GROUP_KEYS[group]))
      .fontSize(FontSize.SECTION)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
      .padding({ left: Space.XL, right: Space.L, top: Space.L, bottom: Space.XS })
  }

  @Builder
  itemRow(item: NavItem) {
    Row() {
      Text(item.glyphKey.startsWith('nav_glyph_') ? T(item.glyphKey) : item.glyphKey)
        .fontSize(FontSize.COMPACT)
        .fontWeight(FontWeight.Medium)
        .fontColor(item.url === this.current ? $r('app.color.text_on_accent') : $r('app.color.accent'))
        .width(30)
        .height(30)
        .textAlign(TextAlign.Center)
        .backgroundColor(item.url === this.current ? $r('app.color.accent') : $r('app.color.accent_surface'))
        .borderRadius(Radius.COMPACT)
        .margin({ right: Space.M })
      Text(T(item.labelKey))
        .fontSize(FontSize.BODY)
        .fontWeight(item.url === this.current ? FontWeight.Medium : FontWeight.Normal)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(Size.ROW_STD)
    .padding({ left: Space.L, right: Space.L })
    .backgroundColor(item.url === this.current ? $r('app.color.selection') : Color.Transparent)
    .onClick(() => {
      this.onPick();
      if (item.url !== this.current) {
        if (item.tab) {
          router.pushUrl({ url: item.url, params: { 'tab': item.tab } });
        } else {
          router.pushUrl({ url: item.url });
        }
      }
    })
  }

  build() {
    Column() {
      Column() {
        Text(T('dsh_mobile'))
          .fontSize(FontSize.HEADER)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        if (this.hostName) {
          Text(this.hostName)
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: Space.XS })
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: Space.XL, right: Space.L, top: Space.XXL, bottom: Space.S })

      Scroll() {
        Column() {
          ForEach([0, 1, 2], (group: number) => {
            this.groupTitle(group)
            ForEach(NAV_ITEMS.filter((it: NavItem) => it.group === group), (item: NavItem) => {
              this.itemRow(item)
            }, (item: NavItem) => item.url + item.labelKey)
          }, (group: number) => 'g' + group)
          Blank().height(Space.XL)
        }
        .width('100%')
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width(NAV_DRAWER_WIDTH)
    .height('100%')
    .backgroundColor($r('app.color.surface'))
  }
}

/**
 * 抽屉浮层：show 为 true 时显示面板 + 遮罩（点遮罩关闭）。
 * 宽屏常驻时页面传 show=true 且 permanent=true（无遮罩、面板贴左），内容区自行留白。
 */
@Component
export struct NavDrawerOverlay {
  @Prop current: string = '';
  @Prop show: boolean = false;
  @Prop permanent: boolean = false;
  onClose: () => void = () => {
  };

  build() {
    if (this.show) {
      Row() {
        NavDrawerPanel({
          current: this.current,
          onPick: () => {
            if (!this.permanent) {
              this.onClose();
            }
          }
        })
          .shadow({ radius: 24, color: $r('app.color.card_shadow'), offsetX: 4 })
        if (!this.permanent) {
          Blank()
            .layoutWeight(1)
            .height('100%')
            .backgroundColor($r('app.color.scrim'))
            .onClick(() => {
              this.onClose();
            })
        }
      }
      .width('100%')
      .height('100%')
      .alignItems(VerticalAlign.Top)
    }
  }
}

/** 页眉左上角菜单按钮（☰），与安卓 DrawerButton 对应。 */
@Component
export struct NavMenuButton {
  onTap: () => void = () => {
  };

  build() {
    Text('☰')
      .fontSize(22)
      .fontColor($r('app.color.text_primary'))
      .width(Size.ICON_HIT)
      .height(Size.ICON_HIT)
      .textAlign(TextAlign.Center)
      .onClick(() => {
        this.onTap();
      })
  }
}
