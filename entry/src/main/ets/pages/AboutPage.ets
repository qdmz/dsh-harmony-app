/**
 * 关于（1.0.6，对齐安卓 1.0.9；1.1.0 对齐安卓 1.1.x 设置页「关于」组）：名称与版本（versionName + versionCode，
 * 与桌面图标名一致）、说明（含 AI 生成标识）、项目地址（Star）、扩展包说明、渠道插件、安卓版、纯 DSH 与扩展包差异、
 * 检查更新；安装命令折叠。
 * 外链点按交给系统浏览器打开（打不开时复制链接）。
 *
 * 1.1.1 合规：「投诉举报」（邮箱 / GitHub Issues，点按复制或打开）与「AI 内容标识说明」。
 *
 * 检查更新（1.0.9）：鸿蒙走华为应用市场，不接安卓的 GitHub Release 口径。
 * 官方方式是 AppGallery Kit 的 updateManager.checkAppUpdate（API 12+）查市场
 * 在架版本，有新版再 showUpdateDialog 弹系统升级框（点升级跳市场详情页）；
 * 另给「在应用市场查看」用 want（ohos.want.action.appdetail +
 * store://appgallery.huawei.com/app/detail?id=<bundleName>）直达详情页兜底
 * （邀请测试/未正式上架时 checkAppUpdate 会抛错，详情页仍可看）。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import Want from '@ohos.app.ability.Want';
import { updateManager } from '@kit.AppGalleryKit';
import { APP_VERSION, APP_VERSION_CODE } from '../common/ApiClient';
import { COMPANION_DOCS, COMPANION_INSTALL_ALL } from '../common/Companion';
import { MC_INSTALL_COMMAND, MC_REPO_URL } from '../common/MobileChannels';
import { FontSize, Radius, Space } from '../common/Design';
import { copyText, openLinkOrCopy } from '../common/Util';
import { PRIVACY_POLICY_URL } from '../common/Privacy';
import { AiTag, CmdBox, PageHeader, SectionTitle } from '../components/Ui';
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay } from '../components/NavDrawer';

const PROJECT_URL: string = 'https://github.com/qdmz/dsh-harmony-app';
const ANDROID_URL: string = 'https://github.com/qdmz/dsh-android-app';
/** 投诉举报渠道（与 AI 安全评估报告 2.7 一致）。 */
const REPORT_EMAIL: string = 'qdmzhost@gmail.com';
const REPORT_ISSUES_URL: string = 'https://github.com/qdmz/dsh-harmony-app/issues';

interface LinkItem {
  glyph: string;
  title: string;
  sub: string;
  url: string;
  highlight: boolean;
}

@Entry
@Component
struct AboutPage {
  @State showDrawer: boolean = false;
  @State updBusy: boolean = false;
  @State updStatus: string = '';
  @State showCmds: boolean = false;

  private versionText(): string {
    return `${APP_VERSION} (${APP_VERSION_CODE})`;
  }

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  /** 应用市场详情页（want 深链；拉不起时退到 App Linking 网页链接）。 */
  async openStoreDetail(): Promise<void> {
    const ctx: common.UIAbilityContext = this.ctx();
    const bundleName: string = ctx.abilityInfo.bundleName;
    const want: Want = {
      action: 'ohos.want.action.appdetail',
      uri: 'store://appgallery.huawei.com/app/detail?id=' + bundleName
    };
    try {
      await ctx.startAbility(want);
    } catch (e) {
      openLinkOrCopy(ctx, 'https://appgallery.huawei.com/app/detail?id=' + bundleName);
    }
  }

  /** 查应用市场是否有新版；有则弹系统升级框（升级跳市场详情页）。 */
  async checkUpdate(): Promise<void> {
    if (this.updBusy) {
      return;
    }
    this.updBusy = true;
    this.updStatus = T('upd_checking');
    try {
      const result: updateManager.CheckUpdateResult = await updateManager.checkAppUpdate(this.ctx());
      if (result.updateAvailable === updateManager.UpdateAvailableCode.LATER_VERSION_EXIST) {
        this.updStatus = T('upd_available');
        await updateManager.showUpdateDialog(this.ctx());
      } else {
        this.updStatus = TF('upd_latest', APP_VERSION);
      }
    } catch (e) {
      // 未正式上架/邀请测试/市场不可用都会抛错：明示并留详情页入口，不当崩溃
      this.updStatus = T('upd_failed');
    } finally {
      this.updBusy = false;
    }
  }

  private links(): LinkItem[] {
    const a: LinkItem = {
      glyph: '★', title: T('find_it_useful_give_it_a_star_on'), sub: PROJECT_URL, url: PROJECT_URL, highlight: true
    };
    const b: LinkItem = {
      glyph: '✉', title: T('message_channels_plugin_dsh_mobile'), sub: MC_REPO_URL, url: MC_REPO_URL, highlight: false
    };
    const c: LinkItem = {
      glyph: '⚙', title: T('server_extension_dsh_mobile'), sub: COMPANION_DOCS, url: COMPANION_DOCS, highlight: false
    };
    const d: LinkItem = {
      glyph: '▣', title: T('about_android_app'), sub: ANDROID_URL, url: ANDROID_URL, highlight: false
    };
    const e: LinkItem = {
      glyph: '§', title: T('privacy_title'), sub: T('privacy_about_sub'), url: PRIVACY_POLICY_URL, highlight: false
    };
    return [a, c, b, d, e];
  }

  build() {
    Stack() {
    Column() {
      PageHeader({
        showMenu: true, onMenu: () => { this.showDrawer = true; },
        title: T('about'), subtitle: TF('dsh_harmonyos_client', APP_VERSION), actionText: '',
        onBack: () => {
          router.back();
        }
      })
      Scroll() {
        Column() {
          Column() {
            Image($r('app.media.app_icon')).width(72).height(72).borderRadius(18)
            Text(T('dsh_mobile_harmonyos')).fontSize(FontSize.H2).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary')).margin({ top: Space.M })
            // 1.1.1：版本一行、协议另起一行小字，均居中并与下方同样的水平内边距（原来一整行贴边换行）
            Text(TF('about_version_line', this.versionText())).fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_secondary')).margin({ top: Space.XS })
              .textAlign(TextAlign.Center).width('100%')
              .padding({ left: Space.PAGE, right: Space.PAGE })
            Text(T('about_protocol_line')).fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary')).margin({ top: 2 })
              .textAlign(TextAlign.Center).width('100%')
              .padding({ left: Space.PAGE, right: Space.PAGE })
            Text(TF('about_desc', this.ctx().abilityInfo.bundleName)).fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary')).margin({ top: Space.S })
              .textAlign(TextAlign.Center)
              .padding({ left: Space.PAGE, right: Space.PAGE })
          }
          .width('100%')
          .padding({ top: Space.XL, bottom: Space.L })

          SectionTitle({ text: T('upd_section') })
          Column() {
            Row() {
              Column() {
                Text(TF('upd_current_version', this.versionText())).fontSize(FontSize.ROW)
                  .fontColor($r('app.color.text_primary'))
                Text(this.updStatus ? this.updStatus : T('upd_note')).fontSize(FontSize.CAPTION)
                  .fontColor($r('app.color.text_tertiary')).margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Text(this.updBusy ? T('upd_checking') : T('check_for_updates'))
                .fontSize(FontSize.COMPACT)
                .fontColor($r('app.color.accent'))
                .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                .backgroundColor($r('app.color.field'))
                .borderRadius(Radius.CHIP)
                .opacity(this.updBusy ? 0.4 : 1)
                .onClick(() => {
                  void this.checkUpdate();
                })
            }
            .width('100%')
            Text(T('upd_open_store'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.accent'))
              .padding({ top: Space.M, bottom: Space.XS })
              .onClick(() => {
                void this.openStoreDetail();
              })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({ left: Space.PAGE, right: Space.PAGE })

          SectionTitle({ text: T('wg_entry') })
          Row() {
            Column() {
              Text(T('wg_entry')).fontSize(FontSize.ROW).fontColor($r('app.color.text_primary'))
              Text(T('wg_entry_sub')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary')).margin({ top: 2 })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Text('›').fontSize(18).fontColor($r('app.color.text_tertiary'))
          }
          .width('100%')
          .padding(Space.M)
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .border({ width: 1, color: $r('app.color.card_border') })
          .margin({ left: Space.PAGE, right: Space.PAGE })
          .onClick(() => {
            router.pushUrl({ url: 'pages/WelcomeGuidePage' });
          })

          SectionTitle({ text: T('projects') })
          Column() {
            ForEach(this.links(), (l: LinkItem, i: number) => {
              Column() {
                if (i > 0) {
                  Divider().color($r('app.color.divider')).margin({ left: 56 })
                }
                Row() {
                  Text(l.glyph)
                    .fontSize(18)
                    .fontColor(l.highlight ? '#F5A623' : $r('app.color.accent'))
                    .width(36)
                    .height(36)
                    .textAlign(TextAlign.Center)
                    .borderRadius(10)
                    .backgroundColor($r('app.color.accent_surface'))
                  Column() {
                    Text(l.title).fontSize(FontSize.ROW).fontWeight(l.highlight ? FontWeight.Medium : FontWeight.Normal)
                      .fontColor($r('app.color.text_primary'))
                    Text(l.sub).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary')).maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  .margin({ left: Space.M })
                  Text('›').fontSize(18).fontColor($r('app.color.text_tertiary'))
                }
                .width('100%')
                .padding({ left: Space.M, right: Space.M, top: Space.M, bottom: Space.M })
                .onClick(() => {
                  openLinkOrCopy(this.ctx(), l.url);
                })
              }
            }, (l: LinkItem) => l.url)
          }
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .border({ width: 1, color: $r('app.color.card_border') })
          .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
          .margin({ left: Space.PAGE, right: Space.PAGE })

          SectionTitle({ text: T('plain_dsh_and_extensions') })
          Text(T('with_only_dsh_and_the_mobile_plugin') +
            T('message_channels_wecom_feishu_wechat') +
            T('credentials_connectors_terminal_and'))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_secondary'))
            .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE })
          Row() {
            Text(T('about_install_cmds')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
            Blank()
            Text(this.showCmds ? '▴' : '▾').fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
          }
          .width('100%')
          .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE + Space.XS, top: Space.L, bottom: Space.S })
          .onClick(() => {
            this.showCmds = !this.showCmds;
          })
          if (this.showCmds) {
            SectionTitle({ text: T('install_the_message_channels_plugin') })
            CmdBox({ cmd: MC_INSTALL_COMMAND })
            SectionTitle({ text: T('install_server_extension_all_modules') })
            CmdBox({ cmd: COMPANION_INSTALL_ALL })
          }

          // 1.1.1 合规：投诉举报（邮箱 / Issues）与 AI 内容标识说明
          SectionTitle({ text: T('about_report_title') })
          Column() {
            Row() {
              Text('✉').fontSize(18).fontColor($r('app.color.accent')).width(36).height(36)
                .textAlign(TextAlign.Center).borderRadius(10).backgroundColor($r('app.color.accent_surface'))
              Column() {
                Text(T('about_report_email')).fontSize(FontSize.ROW).fontColor($r('app.color.text_primary'))
                Text(REPORT_EMAIL).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
                  .copyOption(CopyOptions.LocalDevice)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              .margin({ left: Space.M })
              Text(T('copy')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
            }
            .width('100%')
            .padding(Space.M)
            .onClick(() => {
              copyText(REPORT_EMAIL, T('about_report_email_copied'));
            })
            Divider().color($r('app.color.divider')).margin({ left: 56 })
            Row() {
              Text('!').fontSize(18).fontColor($r('app.color.accent')).width(36).height(36)
                .textAlign(TextAlign.Center).borderRadius(10).backgroundColor($r('app.color.accent_surface'))
              Column() {
                Text(T('about_report_issues')).fontSize(FontSize.ROW).fontColor($r('app.color.text_primary'))
                Text(REPORT_ISSUES_URL).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              .margin({ left: Space.M })
              Text('›').fontSize(18).fontColor($r('app.color.text_tertiary'))
            }
            .width('100%')
            .padding(Space.M)
            .onClick(() => {
              openLinkOrCopy(this.ctx(), REPORT_ISSUES_URL);
            })
            Text(T('about_report_note')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .padding({ left: Space.M, right: Space.M, bottom: Space.M })
          }
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .border({ width: 1, color: $r('app.color.card_border') })
          .margin({ left: Space.PAGE, right: Space.PAGE })

          SectionTitle({ text: T('about_ai_label_title') })
          Row({ space: Space.S }) {
            AiTag()
            Text(T('about_ai_label_desc')).fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary'))
              .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
          .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE })

          // 1.1.1：长声明精简为一行提示（两端一致）
          Text(T('about_notice_short'))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .textAlign(TextAlign.Center)
            .width('100%')
            .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.L, bottom: Space.XXL })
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
      NavDrawerOverlay({ current: 'pages/AboutPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
