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
      glyph: '★', title: '觉得好用？去 GitHub 点个 Star ⭐', sub: PROJECT_URL, url: PROJECT_URL, highlight: true
    };
    const b: LinkItem = {
      glyph: '✉', title: '消息通道插件 dsh-mobile-channels', sub: MC_REPO_URL, url: MC_REPO_URL, highlight: false
    };
    const c: LinkItem = {
      glyph: '⚙', title: '服务器扩展包 DSH Mobile Companion', sub: COMPANION_DOCS, url: COMPANION_DOCS, highlight: false
    };
    return [a, b, c];
  }

  build() {
    Column() {
      PageHeader({
        title: '关于', subtitle: `DSH 鸿蒙客户端 ${APP_VERSION}`, actionText: '',
        onBack: () => {
          router.back();
        }
      })
      Scroll() {
        Column() {
          Column() {
            Image($r('app.media.app_icon')).width(72).height(72).borderRadius(18)
            Text('DSH 移动端（鸿蒙）').fontSize(FontSize.H2).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary')).margin({ top: Space.M })
            Text(`版本 ${APP_VERSION} · 协议 dsh-mobile v2（端到端加密信封）`).fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_secondary')).margin({ top: Space.XS })
          }
          .width('100%')
          .padding({ top: Space.XL, bottom: Space.L })

          SectionTitle({ text: '项目' })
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
          .margin({ left: Space.PAGE, right: Space.PAGE })

          SectionTitle({ text: '纯 DSH 与扩展包' })
          Text('只装 DSH 和移动端插件时：会话、文件、工作区与 Git、插件、模型渠道、定时任务、宿主设置都能用。' +
            '消息通道（企业微信 / 飞书 / 微信 / 钉钉 / Telegram / QQ）需要 DSH 插件 dsh-mobile-channels；' +
            '凭据、连接器、终端、服务器浏览器需要在服务器上装扩展包 DSH Mobile Companion。没装时对应页面只显示安装命令，不会报错。')
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_secondary'))
            .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE })
          SectionTitle({ text: '安装消息通道插件（运行 DSH 的用户，不要 sudo）' })
          CmdBox({ cmd: MC_INSTALL_COMMAND })
          SectionTitle({ text: '安装服务器扩展包（全部模块，root）' })
          CmdBox({ cmd: COMPANION_INSTALL_ALL })

          SectionTitle({ text: '声明' })
          Text('后端接口按 WNLUO/dsh-mobile-plugin 的移动端接口契约实现；界面与交互参考了社区项目 stlin256/DSH-Harmony（AGPL-3.0）' +
            '的公开设计说明与安卓客户端 qdmz/dsh-android-app 的功能，代码、图标与截图均为本工程独立制作。')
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
    .backgroundColor($r('app.color.bg_subtle'))
  }
}
