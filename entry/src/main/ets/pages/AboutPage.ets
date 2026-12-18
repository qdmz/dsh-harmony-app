/**
 * 关于（1.0.6，对齐安卓 1.0.9）：版本、项目地址（Star）、消息通道插件、服务器扩展包说明与安装命令、协议与设计声明。
 * 外链点按交给系统浏览器打开（打不开时复制链接）。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import { APP_VERSION } from '../common/ApiClient';
import { COMPANION_DOCS, COMPANION_INSTALL_ALL } from '../common/Companion';
import { MC_INSTALL_COMMAND, MC_REPO_URL } from '../common/MobileChannels';
import { FontSize, Radius, Space } from '../common/Design';
import { openLinkOrCopy } from '../common/Util';
import { CmdBox, PageHeader, SectionTitle } from '../components/Ui';
import { T, TF } from '../common/I18n';

const PROJECT_URL: string = 'https://github.com/qdmz/dsh-harmony-app';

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
  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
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
    return [a, b, c];
  }

  build() {
    Column() {
      PageHeader({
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
            Text(TF('version_protocol_dsh_mobile_v2_end', APP_VERSION)).fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_secondary')).margin({ top: Space.XS })
          }
          .width('100%')
          .padding({ top: Space.XL, bottom: Space.L })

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
          SectionTitle({ text: T('install_the_message_channels_plugin') })
          CmdBox({ cmd: MC_INSTALL_COMMAND })
          SectionTitle({ text: T('install_server_extension_all_modules') })
          CmdBox({ cmd: COMPANION_INSTALL_ALL })

          SectionTitle({ text: T('notice') })
          Text(T('the_backend_follows_the_mobile_api_2') +
            T('s_public_design_notes_and_the'))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_tertiary'))
            .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, bottom: Space.XXL })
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
  }
}
