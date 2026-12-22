/**
 * 新用户欢迎引导（与安卓 1.1.5 对齐）：4 屏，可跳过，底部圆点 + 下一步，最后一屏「开始配对」进配对页。
 *  1 DSH 是什么 / 手机端能做什么
 *  2 在电脑或服务器安装 DSH 与移动端插件（写明必须装 WNLUO 的 dsh-mobile-plugin；Linux/macOS、Windows 一键命令，
 *    jsDelivr / GitHub 备用；已装 DSH 只需装插件 + dsh web 重启；profile 方式运行）
 *  3 连接配对（电脑打开二维码 → 扫码或在扫码界面从相册选截图；局域网 / 中转；常见报错）
 *  4 可选：服务器扩展包 DSH Mobile Companion 与消息通道插件（安装命令折叠）
 * 入口：首次启动（未配对且没看过）由 Index 分发进来；设置 → 关于、关于页、配对页可重看。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import { putSetting } from '../common/Store';
import { FontSize, Radius, Space, Size } from '../common/Design';
import { T, TF, isEnglish } from '../common/I18n';
import { openLinkOrCopy } from '../common/Util';
import {
  GUIDE_DOC_EN, GUIDE_DOC_ZH, GUIDE_PAGE_COUNT, GUIDE_PLUGIN_REPO, SETTING_GUIDE_SEEN, guideChannelsInstall,
  guideCompanionInstall, guidePairCommand, guidePluginAdd, guideRestartCommand, guideStartCommand, guideUnixInstall,
  guideWindowsInstall
} from '../common/Onboarding';
import { CmdBox, InfoBanner, SectionTitle } from '../components/Ui';
import { PrimaryButton } from '../components/Kit';

class GuideItem {
  glyph: string;
  title: string;
  desc: string;

  constructor(glyph: string, title: string, desc: string) {
    this.glyph = glyph;
    this.title = title;
    this.desc = desc;
  }
}

@Entry
@Component
struct WelcomeGuidePage {
  @State curPage: number = 0;
  /** 从设置 / 关于 / 配对页进来重看（栈里有上一页）。 */
  @State fromInside: boolean = false;
  @State osTab: string = 'unix';
  @State startOpen: boolean = false;
  @State companionOpen: boolean = false;
  @State channelsOpen: boolean = false;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  aboutToAppear(): void {
    try {
      this.fromInside = Number(router.getLength()) > 1;
    } catch (e) {
      this.fromInside = false;
    }
  }

  /** 翻页：改 curPage，Swiper 的 index 跟着动（onChange 再回写，手势滑动也同步）。 */
  goTo(i: number): void {
    this.curPage = Math.max(0, Math.min(GUIDE_PAGE_COUNT - 1, i));
  }

  onBackPress(): boolean {
    if (this.curPage > 0) {
      this.goTo(this.curPage - 1);
      return true;
    }
    void this.finish(false);
    return true;
  }

  /** 看完 / 跳过：记住；startPairing=true 进配对页，否则重看时返回上一页、首次时也进配对页（未配对无处可回）。 */
  async finish(startPairing: boolean): Promise<void> {
    try {
      await putSetting(this.ctx(), SETTING_GUIDE_SEEN, '1');
    } catch (e) {
      // 记不住只是下次还会显示，不拦着用户
    }
    if (this.fromInside && !startPairing) {
      router.back();
      return;
    }
    if (this.fromInside) {
      // 从配对页进来时 Single 模式把已有的配对页提到栈顶，不重复压栈
      router.pushUrl({ url: 'pages/PairPage' }, router.RouterMode.Single);
      return;
    }
    router.replaceUrl({ url: 'pages/PairPage' });
  }

  @Builder
  hero(glyph: string, title: string, sub: string) {
    Column() {
      Text(glyph)
        .fontSize(30)
        .fontColor($r('app.color.text_on_accent'))
        .width(64)
        .height(64)
        .textAlign(TextAlign.Center)
        .borderRadius(20)
        .backgroundColor($r('app.color.accent'))
      Text(title)
        .fontSize(FontSize.H1 + 2)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .textAlign(TextAlign.Center)
        .margin({ top: Space.M })
      Text(sub)
        .fontSize(FontSize.ROW)
        .fontColor($r('app.color.text_secondary'))
        .textAlign(TextAlign.Center)
        .margin({ top: Space.S })
    }
    .width('100%')
    .padding({ left: Space.XL, right: Space.XL, top: Space.M, bottom: Space.S })
  }

  @Builder
  card(items: GuideItem[]) {
    Column() {
      ForEach(items, (it: GuideItem, i: number) => {
        Column() {
          if (i > 0) {
            Divider().color($r('app.color.divider')).margin({ left: 56 })
          }
          Row() {
            Text(it.glyph)
              .fontSize(16)
              .fontColor($r('app.color.accent'))
              .width(36)
              .height(36)
              .textAlign(TextAlign.Center)
              .borderRadius(10)
              .backgroundColor($r('app.color.accent_surface'))
            Column() {
              Text(it.title).fontSize(FontSize.ROW).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_primary'))
              if (it.desc) {
                Text(it.desc).fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary')).margin({ top: 2 })
              }
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            .margin({ left: Space.M })
          }
          .alignItems(VerticalAlign.Top)
          .width('100%')
          .padding(Space.M)
        }
      }, (it: GuideItem) => it.title)
    }
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .margin({ left: Space.PAGE, right: Space.PAGE })
  }

  @Builder
  label(text: string) {
    Text(text)
      .fontSize(FontSize.CAPTION)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
      .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.S })
  }

  @Builder
  fold(title: string, open: boolean, toggle: () => void) {
    Row() {
      Text(title).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
      Blank()
      Text(open ? '▴' : '▾').fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
    }
    .width('100%')
    .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE + Space.XS, top: Space.M, bottom: Space.S })
    .onClick(() => {
      toggle();
    })
  }

  @Builder
  osChip(key: string, text: string) {
    Text(text)
      .fontSize(FontSize.COMPACT)
      .fontColor(this.osTab === key ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
      .padding({ left: Space.L, right: Space.L })
      .height(Size.DENSE)
      .borderRadius(Radius.PILL)
      .backgroundColor(this.osTab === key ? $r('app.color.accent') : $r('app.color.field'))
      .margin({ right: Space.S })
      .onClick(() => {
        this.osTab = key;
      })
  }

  // ---------- 1. DSH 是什么 ----------
  @Builder
  pageIntro() {
    Scroll() {
      Column() {
        this.hero('◆', T('wg_intro_title'), T('wg_intro_sub'))
        SectionTitle({ text: T('wg_intro_can') })
        this.card([
          new GuideItem('💬', T('wg_f_chat'), T('wg_f_chat_d')),
          new GuideItem('📁', T('wg_f_files'), T('wg_f_files_d')),
          new GuideItem('⚙', T('wg_f_manage'), T('wg_f_manage_d')),
          new GuideItem('🔒', T('wg_f_e2ee'), T('wg_f_e2ee_d'))
        ])
        Row().height(Space.M)
        InfoBanner({ text: T('wg_intro_next'), tone: 'info' })
      }
      .width('100%')
      .padding({ bottom: Space.L })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }

  // ---------- 2. 安装 ----------
  @Builder
  pageInstall() {
    Scroll() {
      Column() {
        this.hero('⌨', T('wg_install_title'), T('wg_install_sub'))
        InfoBanner({ text: T('wg_plugin_required'), tone: 'warn' })
        Text('github.com/WNLUO/dsh-mobile-plugin ↗')
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .width('100%')
          .padding({ left: Space.PAGE + Space.XS, top: Space.S, bottom: Space.XS })
          .onClick(() => {
            openLinkOrCopy(this.ctx(), GUIDE_PLUGIN_REPO);
          })
        Row() {
          this.osChip('unix', 'Linux / macOS')
          this.osChip('win', 'Windows')
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
        if (this.osTab === 'unix') {
          this.label(T('wg_install_unix_hint'))
          CmdBox({ cmd: guideUnixInstall(false) })
          this.label(T('if_jsdelivr_is_unreachable_use'))
          CmdBox({ cmd: guideUnixInstall(true) })
          this.label(T('wg_install_unix_opts'))
        } else {
          this.label(T('wg_install_win_hint'))
          CmdBox({ cmd: guideWindowsInstall(false) })
          this.label(T('if_jsdelivr_is_unreachable_use'))
          CmdBox({ cmd: guideWindowsInstall(true) })
        }
        Row().height(Space.M)
        InfoBanner({ text: T('wg_install_profile'), tone: 'warn' })
        this.fold(T('wg_install_manual'), this.startOpen, () => {
          this.startOpen = !this.startOpen;
        })
        if (this.startOpen) {
          CmdBox({ cmd: guideStartCommand('web', 3080) })
          this.label(T('wg_install_manual_d'))
        }
        SectionTitle({ text: T('wg_plugin_only') })
        this.card([new GuideItem('1', T('wg_po_s1'), T('wg_po_s1_d'))])
        CmdBox({ cmd: guidePluginAdd('web') })
        Row().height(Space.S)
        this.card([new GuideItem('2', T('wg_po_s2'), T('wg_po_s2_d'))])
        CmdBox({ cmd: guideRestartCommand('web') })
        Row().height(Space.S)
        this.card([new GuideItem('3', T('wg_po_s3'), T('wg_po_s3_d'))])
        CmdBox({ cmd: guidePairCommand('web') })
        Text(T('wg_full_guide'))
          .fontSize(FontSize.ROW)
          .fontColor($r('app.color.accent'))
          .width('100%')
          .padding({ left: Space.PAGE + Space.XS, top: Space.M, bottom: Space.S })
          .onClick(() => {
            openLinkOrCopy(this.ctx(), isEnglish() ? GUIDE_DOC_EN : GUIDE_DOC_ZH);
          })
      }
      .width('100%')
      .padding({ bottom: Space.L })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }

  // ---------- 3. 配对 ----------
  @Builder
  pagePair() {
    Scroll() {
      Column() {
        this.hero('▦', T('wg_pair_title'), T('wg_pair_sub'))
        SectionTitle({ text: T('wg_steps') })
        this.card([
          new GuideItem('1', T('wg_pair_s1'), T('wg_pair_s1_d')),
          new GuideItem('2', T('wg_pair_s2'), T('wg_pair_s2_d'))
        ])
        Row().height(Space.S)
        CmdBox({ cmd: guidePairCommand('web') })
        this.card([
          new GuideItem('3', T('wg_pair_s3'), T('wg_pair_s3_d')),
          new GuideItem('⧉', T('wg_pair_multi'), T('wg_pair_multi_d'))
        ])
        SectionTitle({ text: T('wg_lan_relay') })
        this.card([
          new GuideItem('⌂', T('wg_lan'), T('wg_lan_d')),
          new GuideItem('☁', T('wg_relay'), T('wg_relay_d'))
        ])
        SectionTitle({ text: T('wg_errors') })
        this.card([
          new GuideItem('↻', T('wg_err_expired'), T('wg_err_expired_d')),
          new GuideItem('▦', T('wg_err_scan'), T('wg_err_scan_d')),
          new GuideItem('!', T('wg_err_conn'), T('wg_err_conn_d'))
        ])
      }
      .width('100%')
      .padding({ bottom: Space.L })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }

  // ---------- 4. 可选扩展 ----------
  @Builder
  pageExtras() {
    Scroll() {
      Column() {
        this.hero('✚', T('wg_extras_title'), T('wg_extras_sub'))
        SectionTitle({ text: T('wg_companion') })
        this.card([
          new GuideItem('🔑', T('wg_c_vault'), T('wg_c_vault_d')),
          new GuideItem('⌨', T('wg_c_term'), T('wg_c_term_d')),
          new GuideItem('🔗', T('wg_c_conn'), T('wg_c_conn_d')),
          new GuideItem('👥', T('wg_c_agents'), T('wg_c_agents_d'))
        ])
        this.fold(T('wg_install_cmd'), this.companionOpen, () => {
          this.companionOpen = !this.companionOpen;
        })
        if (this.companionOpen) {
          CmdBox({ cmd: guideCompanionInstall(false) })
          this.label(T('if_jsdelivr_is_unreachable_use'))
          CmdBox({ cmd: guideCompanionInstall(true) })
        }
        SectionTitle({ text: T('wg_channels') })
        this.card([
          new GuideItem('✉', T('wg_ch_im'), T('wg_ch_im_d'))
        ])
        this.fold(T('wg_install_cmd'), this.channelsOpen, () => {
          this.channelsOpen = !this.channelsOpen;
        })
        if (this.channelsOpen) {
          CmdBox({ cmd: guideChannelsInstall() })
          this.label(T('wg_ch_restart'))
        }
        Row().height(Space.M)
        InfoBanner({ text: T('wg_ready'), tone: 'ok' })
      }
      .width('100%')
      .padding({ bottom: Space.L })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }

  build() {
    Column() {
      Row() {
        Text(TF('wg_progress', this.curPage + 1, GUIDE_PAGE_COUNT))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
        Text(this.curPage >= GUIDE_PAGE_COUNT - 1 ? T('wg_close') : T('wg_skip'))
          .fontSize(FontSize.ROW)
          .fontColor($r('app.color.accent'))
          .height(44)
          .padding({ left: Space.M, right: Space.M })
          .onClick(() => {
            void this.finish(false);
          })
      }
      .width('100%')
      .padding({ left: Space.XL, right: Space.XS, top: Space.S })

      Swiper() {
        this.pageIntro()
        this.pageInstall()
        this.pagePair()
        this.pageExtras()
      }
      .index(this.curPage)
      .loop(false)
      .autoPlay(false)
      .indicator(false)
      .layoutWeight(1)
      .width('100%')
      .onChange((i: number) => {
        this.curPage = i;
      })

      Column() {
        Row() {
          ForEach([0, 1, 2, 3], (i: number) => {
            Row()
              .width(i === this.curPage ? 22 : 8)
              .height(8)
              .borderRadius(4)
              .backgroundColor(i === this.curPage ? $r('app.color.accent') : $r('app.color.divider'))
              .margin({ left: 4, right: 4 })
          }, (i: number) => i.toString())
        }
        .justifyContent(FlexAlign.Center)
        .width('100%')
        Row() {
          if (this.curPage > 0) {
            Text(T('wg_prev'))
              .fontSize(FontSize.H3)
              .fontColor($r('app.color.text_primary'))
              .height(Size.BUTTON)
              .padding({ left: Space.XL, right: Space.XL })
              .borderRadius(Radius.PILL)
              .border({ width: 1, color: $r('app.color.card_border') })
              .margin({ right: Space.M })
              .onClick(() => {
                this.goTo(this.curPage - 1);
              })
          }
          Column() {
            PrimaryButton({
              label: this.curPage >= GUIDE_PAGE_COUNT - 1 ? T('wg_start_pairing') : T('wg_next'),
              onTap: () => {
                if (this.curPage >= GUIDE_PAGE_COUNT - 1) {
                  void this.finish(true);
                } else {
                  this.goTo(this.curPage + 1);
                }
              }
            })
          }
          .layoutWeight(1)
        }
        .width('100%')
        .margin({ top: Space.M })
      }
      .width('100%')
      .padding({ left: Space.XL, right: Space.XL, top: Space.M, bottom: Space.L })
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
  }
}
