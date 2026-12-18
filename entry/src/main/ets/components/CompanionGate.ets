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
import { T, TF } from '../common/I18n';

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
      SectionTitle({ text: T('run_on_the_server_where_dsh_runs') })
      CmdBox({ cmd: companionInstallCommand(this.modules, false, true) })
      Text(T('if_jsdelivr_is_unreachable_use')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
        .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
      CmdBox({ cmd: companionInstallCommand(this.modules, true, true) })
      Text(T('without_root_pure_node_modules_only')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
        .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
      CmdBox({ cmd: companionInstallCommand(this.modules.filter((m: string) => m !== 'browser'), false, false) })
      Text(T('all_modules_credentials_connectors')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
        .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
      CmdBox({ cmd: companionInstallCommand(['all'], false, true) })
      InfoBanner({
        text: T('you_can_also_install_the_plugin_form') +
          COMPANION_PLUGIN_SPEC,
        tone: 'info'
      })
      Text(T('full_guide_github'))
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
            Text(TF('connecting_to_host_localhost_through', HUB_PORT))
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ top: Space.M })
          }
          .width('100%')
          .padding({ top: 120 })
        } else if (this.phase === 'not-installed') {
          InfoBanner({
            text: TF('needs_the_dsh_mobile_companion', this.feature) +
              T('sessions_files_plugins_models'),
            tone: 'info'
          })
          CompanionInstallGuide({ modules: this.modules })
          if (this.error) {
            Text(T('probe_result') + this.error).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
              .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
          }
          Button(T('installed_check_again'))
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .margin({ top: Space.M, bottom: Space.XXL })
            .onClick(() => {
              this.onRetry();
            })
        } else if (this.phase === 'needs-pairing') {
          InfoBanner({
            text: T('this_servers_extension_is_already'),
            tone: 'warn'
          })
          CmdBox({ cmd: 'sudo dsh-companion reset-pairing' })
          Text(T('plugin_form_non_root_install_dsh')).fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary')).padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
          Button(T('cleared_reconnecting'))
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .margin({ top: Space.M })
            .onClick(() => {
              this.onRetry();
            })
        } else if (this.phase === 'failed') {
          InfoBanner({ text: T('can_t_reach_the_hosts_extension') + this.error, tone: 'error' })
          Text(T('the_extension_goes_through_the'))
            .fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
            .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
          Row({ space: Space.S }) {
            Button(T('retry'))
              .fontSize(FontSize.ROW)
              .backgroundColor($r('app.color.accent'))
              .fontColor($r('app.color.text_on_accent'))
              .onClick(() => {
                this.onRetry();
              })
            Button(T('copy_diagnostics'))
              .fontSize(FontSize.ROW)
              .backgroundColor($r('app.color.accent_surface'))
              .fontColor($r('app.color.accent'))
              .onClick(() => {
                copyText(`companion ${HUB_PORT}: ${this.error}`, T('diagnostics_copied'));
              })
          }
          .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
          .width('100%')
          SectionTitle({ text: T('not_installed_yet') })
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
