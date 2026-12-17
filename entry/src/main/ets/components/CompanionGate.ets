/**
 * 扩展包（DSH Mobile Companion）连接的统一画面：连接中 / 需要安装扩展包 / 需在服务器上清除配对 / 连不上。
 * 只装了 DSH + 移动端插件时 8932 上没有服务 → 显示安装命令而不是报错（1.0.6，对齐安卓 CompanionGate）。
 */
import common from '@ohos.app.ability.common';
import deviceInfo from '@ohos.deviceInfo';
import {
  COMPANION_DOCS, COMPANION_PLUGIN_SPEC, CompanionPhase, HUB_PORT, companionInstallCommand
} from '../common/Companion';
import { FontSize, Space } from '../common/Design';
import { copyText, openLinkOrCopy } from '../common/Util';
import { CmdBox, InfoBanner, SectionTitle } from './Ui';

/** 认领扩展包时上报的设备名（只用 ASCII，避免中文头 / 名称在链路上出问题）。 */
export function companionDeviceName(): string {
  let model: string = '';
  try {
    model = deviceInfo.productModel || deviceInfo.marketName || '';
  } catch (e) {
    model = '';
  }
  const ascii: string = model.split('').filter((ch: string) => ch.charCodeAt(0) < 128).join('').trim();
  return 'HarmonyOS ' + (ascii ? ascii : 'phone');
}

@Component
export struct CompanionInstallGuide {
  @Prop modules: string[] = [];

  build() {
    Column() {
      SectionTitle({ text: '在 DSH 所在服务器上执行' })
      CmdBox({ cmd: companionInstallCommand(this.modules, false, true) })
      Text('jsDelivr 不通时改用 GitHub：').fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
        .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
      CmdBox({ cmd: companionInstallCommand(this.modules, true, true) })
      Text('没有 root（只装纯 Node 模块，以当前用户运行）：').fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
        .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
      CmdBox({ cmd: companionInstallCommand(this.modules.filter((m: string) => m !== 'browser'), false, false) })
      Text('全部模块（凭据、连接器、终端、服务器浏览器）：').fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
        .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
      CmdBox({ cmd: companionInstallCommand(['all'], false, true) })
      InfoBanner({
        text: '也可以在 DSH 网页版「插件」页按 spec 安装插件形态（不需要 root，但凭据库与 agent 同一系统用户，隔离较弱）：' +
          COMPANION_PLUGIN_SPEC,
        tone: 'info'
      })
      Text('完整说明（GitHub）')
        .fontSize(FontSize.ROW)
        .fontColor($r('app.color.accent'))
        .padding({ left: Space.PAGE + Space.XS, top: Space.S, bottom: Space.S })
        .width('100%')
        .onClick(() => {
          openLinkOrCopy(getContext(this) as common.UIAbilityContext, COMPANION_DOCS);
        })
    }
    .width('100%')
  }
}

@Component
export struct CompanionGate {
  @Prop phase: string = 'connecting';
  @Prop error: string = '';
  @Prop feature: string = '';
  @Prop modules: string[] = [];
  onRetry: () => void = () => {
  };

  build() {
    Scroll() {
      Column() {
        if (this.phase === 'connecting') {
          Column() {
            LoadingProgress().width(36).height(36)
            Text(`正在经加密预览管道连接宿主 localhost:${HUB_PORT}…`)
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ top: Space.M })
          }
          .width('100%')
          .padding({ top: 120 })
        } else if (this.phase === 'not-installed') {
          InfoBanner({
            text: `「${this.feature}」需要在 DSH 所在服务器上安装扩展包 DSH Mobile Companion。只装 DSH 和移动端插件时，` +
              '会话、文件、插件、模型、定时任务、消息通道等核心功能照常可用。',
            tone: 'info'
          })
          CompanionInstallGuide({ modules: this.modules })
          if (this.error) {
            Text('探测结果：' + this.error).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
              .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
          }
          Button('装好了，重新检测')
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .margin({ top: Space.M, bottom: Space.XXL })
            .onClick(() => {
              this.onRetry();
            })
        } else if (this.phase === 'needs-pairing') {
          InfoBanner({
            text: '这台服务器的扩展包已经和另一台手机（或这台手机重装前）配对。为安全起见，需要在服务器上清除配对后再连接：',
            tone: 'warn'
          })
          CmdBox({ cmd: 'sudo dsh-companion reset-pairing' })
          Text('插件形态 / 非 root 安装：dsh-companion reset-pairing（不加 sudo）').fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary')).padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
          Button('已清除，重新连接')
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .margin({ top: Space.M })
            .onClick(() => {
              this.onRetry();
            })
        } else if (this.phase === 'failed') {
          InfoBanner({ text: '连不上宿主的扩展包：' + this.error, tone: 'error' })
          Text('扩展包走的是加密预览管道（宿主插件 /preview）。经中转时中转需放行 WebSocket 升级。')
            .fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
            .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
          Row({ space: Space.S }) {
            Button('重试')
              .fontSize(FontSize.ROW)
              .backgroundColor($r('app.color.accent'))
              .fontColor($r('app.color.text_on_accent'))
              .onClick(() => {
                this.onRetry();
              })
            Button('复制诊断')
              .fontSize(FontSize.ROW)
              .backgroundColor($r('app.color.accent_surface'))
              .fontColor($r('app.color.accent'))
              .onClick(() => {
                copyText(`companion ${HUB_PORT}: ${this.error}`, '已复制诊断');
              })
          }
          .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
          .width('100%')
          SectionTitle({ text: '还没安装？' })
          CompanionInstallGuide({ modules: this.modules })
        }
      }
      .width('100%')
      .padding({ bottom: Space.XXL })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }
}

/** 页面判断是否需要显示 CompanionGate（非 ready 都显示）。 */
export function gateVisible(phase: CompanionPhase): boolean {
  return phase !== 'ready';
}
