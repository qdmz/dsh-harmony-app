/**
 * 扩展包（DSH Mobile Companion）连接的统一画面：连接中 / 需要安装扩展包 / 需在服务器上清除配对 / 连不上。
 * 只装了 DSH + 移动端插件时 8932 上没有服务 → 显示安装命令而不是报错（1.0.6，对齐安卓 CompanionGate）。
 */
import common from '@ohos.app.ability.common';
import deviceInfo from '@ohos.deviceInfo';
import {
  COMPANION_DOCS, COMPANION_DOCTOR_COMMAND, COMPANION_PLUGIN_SPEC, COMPANION_SYSTEMD_START, COMPANION_UP_COMMAND,
  CompanionPhase, HUB_PORT, KEY_WAKE_DIAG,
  NOT_RUNNING_CODE, SILENT_ABSENT_CODE, SILENT_NOANSWER_CODE, companionInstallCommand, companionUpgradeCommand,
  requestForceWake, requestWakeSkip
} from '../common/Companion';
import { FontSize, Space } from '../common/Design';
import { copyText, openLinkOrCopy } from '../common/Util';
import { CmdBox, InfoBanner, SectionTitle } from './Ui';
import { handshakeHint, isPipeFault } from '../common/PreviewPipe';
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

/** 错误文字形如「preview-eof: …」时取出码（connectCompanion 的约定）。 */
export function gateErrorCode(error: string): string {
  const at: number = error.indexOf(':');
  const head: string = at > 0 ? error.substring(0, at).trim() : '';
  return /^[a-z0-9-]+$/.test(head) ? head : '';
}

/**
 * 安装命令：默认只显示一条主命令，其余（GitHub 源 / 无 root / 全部模块 / 插件形态）折叠在「更多安装方式」里，
 * 不再每页铺满（1.1.0，用户反馈）。
 */
@Component
export struct CompanionInstallGuide {
  @Prop modules: string[] = [];
  @State expanded: boolean = false;

  build() {
    Column() {
      SectionTitle({ text: T('run_on_the_server_where_dsh_runs') })
      CmdBox({ cmd: companionInstallCommand(this.modules, false, true) })
      Row() {
        Text(this.expanded ? T('cg_less_install_options') : T('cg_more_install_options'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
        Blank()
        Text(this.expanded ? '▴' : '▾').fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
      }
      .width('100%')
      .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE + Space.XS, top: Space.S, bottom: Space.S })
      .onClick(() => {
        this.expanded = !this.expanded;
      })
      if (this.expanded) {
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
    }
    .width('100%')
  }
}

/** 服务器上拉起扩展包的命令（1.1.2，对齐安卓 1.1.8 CompanionStartCommands）。 */
@Component
export struct CompanionStartCommands {
  build() {
    Column() {
      Text(T('cw_start_hint')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
        .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.M }).width('100%')
      CmdBox({ cmd: COMPANION_UP_COMMAND })
      Text(T('cw_start_systemd')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
        .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.XS }).width('100%')
      CmdBox({ cmd: COMPANION_SYSTEMD_START })
      Text(T('cw_start_doctor')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
        .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.XS }).width('100%')
      CmdBox({ cmd: COMPANION_DOCTOR_COMMAND })
      Text(T('cw_start_upgrade')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
        .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.XS }).width('100%')
      CmdBox({ cmd: companionUpgradeCommand() })
    }
    .width('100%')
  }
}

/** 中性提示卡：图标 + 标题 + 说明（「未安装」用它，不用红色错误条）。 */
@Component
export struct NeutralCard {
  @Prop glyph: string = '⊕';
  @Prop title: string = '';
  @Prop text: string = '';

  build() {
    Column() {
      Text(this.glyph)
        .fontSize(26)
        .fontColor($r('app.color.accent'))
        .width(56)
        .height(56)
        .textAlign(TextAlign.Center)
        .borderRadius(28)
        .backgroundColor($r('app.color.accent_surface'))
      Text(this.title)
        .fontSize(FontSize.ROW)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .margin({ top: Space.M })
        .textAlign(TextAlign.Center)
      Text(this.text)
        .fontSize(FontSize.COMPACT)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: Space.S })
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.XL, bottom: Space.M })
    .alignItems(HorizontalAlign.Center)
  }
}

@Component
export struct CompanionGate {
  @Prop phase: string = 'connecting';
  @Prop error: string = '';
  @Prop feature: string = '';
  @Prop modules: string[] = [];
  @State showInstall: boolean = false;
  /** 唤醒进度（connectCompanion 经 AppStorage 写，1.1.2）。 */
  @StorageProp('companion_wake_step') wakeStep: string = '';
  @StorageProp('companion_wake_waking') waking: boolean = false;
  @StorageProp('companion_wake_skip') skipWait: boolean = false;
  @StorageProp('companion_wake_retries') wakeRetries: number = 0;
  onRetry: () => void = () => {
  };

  /** 「尝试拉起」：下一次连接强制唤醒 + 退避重试。 */
  private tryWake(): void {
    requestForceWake();
    this.onRetry();
  }

  private diagText(): string {
    const d: string | undefined = AppStorage.get<string>(KEY_WAKE_DIAG);
    return `companion ${HUB_PORT} · ${this.phase}: ${this.error}` + (d ? '\n' + d : '');
  }

  private waitedPrefix(): string {
    return this.wakeRetries > 0 ? TF('cw_waited_prefix', this.wakeRetries) : '';
  }

  /** 「尝试拉起」+「复制诊断」。 */
  @Builder
  wakeRow() {
    Row({ space: Space.S }) {
      Button(T('cw_try_start'))
        .fontSize(FontSize.ROW)
        .backgroundColor($r('app.color.accent'))
        .fontColor($r('app.color.text_on_accent'))
        .onClick(() => {
          this.tryWake();
        })
      Button(T('copy_diagnostics'))
        .fontSize(FontSize.ROW)
        .backgroundColor($r('app.color.accent_surface'))
        .fontColor($r('app.color.accent'))
        .onClick(() => {
          copyText(this.diagText(), T('diagnostics_copied'));
        })
    }
    .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
    .width('100%')
  }

  @Builder
  moreInstallToggle() {
    Row() {
      Text(T('cg_more_install_options')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
      Blank()
      Text(this.showInstall ? '▴' : '▾').fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
    }
    .width('100%')
    .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE + Space.XS, top: Space.L, bottom: Space.S })
    .onClick(() => {
      this.showInstall = !this.showInstall;
    })
  }

  @Builder
  actionRow(primary: string) {
    Row({ space: Space.S }) {
      Button(primary)
        .fontSize(FontSize.ROW)
        .backgroundColor($r('app.color.accent'))
        .fontColor($r('app.color.text_on_accent'))
        .onClick(() => {
          this.onRetry();
        })
      if (this.error) {
        Button(T('copy_diagnostics'))
          .fontSize(FontSize.ROW)
          .backgroundColor($r('app.color.accent_surface'))
          .fontColor($r('app.color.accent'))
          .onClick(() => {
            copyText(this.diagText(), T('diagnostics_copied'));
          })
      }
    }
    .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
    .width('100%')
  }

  build() {
    Scroll() {
      Column() {
        if (this.phase === 'connecting') {
          Column() {
            LoadingProgress().width(36).height(36)
            Text(this.wakeStep ? this.wakeStep : TF('connecting_to_host_localhost_through', HUB_PORT))
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_tertiary'))
              .textAlign(TextAlign.Center)
              .padding({ left: Space.PAGE, right: Space.PAGE })
              .margin({ top: Space.M })
            if (this.waking) {
              Button(T('cw_stop_waiting'))
                .fontSize(FontSize.ROW)
                .enabled(!this.skipWait)
                .backgroundColor($r('app.color.accent_surface'))
                .fontColor($r('app.color.accent'))
                .margin({ top: Space.M })
                .onClick(() => {
                  requestWakeSkip();
                })
            }
          }
          .width('100%')
          .padding({ top: 120 })
        } else if (this.phase === 'not-installed') {
          NeutralCard({
            glyph: '⊕',
            title: TF('cg_needs_companion_title', this.feature),
            text: T('sessions_files_plugins_models')
          })
          CompanionInstallGuide({ modules: this.modules })
          this.actionRow(T('installed_check_again'))
          if (this.error) {
            Text(T('probe_result') + this.error).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
              .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.S }).width('100%')
          }
        } else if (this.phase === 'needs-pairing') {
          InfoBanner({
            text: T('this_servers_extension_is_already'),
            tone: 'warn'
          })
          CmdBox({ cmd: 'sudo dsh-companion reset-pairing' })
          Text(T('plugin_form_non_root_install_dsh')).fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary')).padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
          this.actionRow(T('cleared_reconnecting'))
        } else if (this.phase === 'failed' && gateErrorCode(this.error) === NOT_RUNNING_CODE) {
          // 装过（手机认领过 / 唤醒器看到安装配置），唤醒 + 重试后仍不回应（1.1.2）
          NeutralCard({ glyph: '↻', title: T('cw_notrunning_title'), text: this.waitedPrefix() + T('cw_notrunning_text') })
          this.wakeRow()
          CompanionStartCommands()
          Text(T('cg_silent_relay')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
            .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.S }).width('100%')
          this.moreInstallToggle()
          if (this.showInstall) {
            CompanionInstallGuide({ modules: this.modules })
          }
        } else if (this.phase === 'failed' && gateErrorCode(this.error) === SILENT_ABSENT_CODE) {
          // 判断不了装没装：可能未安装或未运行（1.1.1；1.1.2 起先唤醒重试，再给「尝试拉起」与拉起命令）
          NeutralCard({ glyph: '⊕', title: T('cg_silent_title'), text: this.waitedPrefix() + TF('cw_silent_text', HUB_PORT) })
          this.wakeRow()
          CompanionStartCommands()
          Text(T('cw_not_installed_yet')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
            .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.L }).width('100%')
          CmdBox({ cmd: companionInstallCommand(['all'], false, true) })
          this.actionRow(T('installed_check_again'))
          Text(T('cg_silent_relay')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
            .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.S }).width('100%')
          this.moreInstallToggle()
          if (this.showInstall) {
            CompanionInstallGuide({ modules: this.modules })
          }
        } else if (this.phase === 'failed' && gateErrorCode(this.error) === SILENT_NOANSWER_CODE) {
          NeutralCard({ glyph: '!', title: T('cg_noanswer_title'), text: TF('cg_noanswer_text', HUB_PORT) })
          CmdBox({ cmd: 'systemctl status dsh-companion' })
          CmdBox({ cmd: 'sudo systemctl restart dsh-companion' })
          CmdBox({ cmd: COMPANION_DOCTOR_COMMAND })
          this.wakeRow()
          this.actionRow(T('retry'))
        } else if (this.phase === 'failed') {
          if (isPipeFault(gateErrorCode(this.error))) {
            // 管道 / 中转故障：不是「没装」，也不满屏红——黄色说明 + 原因 + 修法
            NeutralCard({ glyph: '⇄', title: T('cg_pipe_down_title'), text: T('cg_pipe_down_text') })
            InfoBanner({ text: this.error, tone: 'warn' })
            if (handshakeHint(0, gateErrorCode(this.error))) {
              Text(handshakeHint(0, gateErrorCode(this.error)))
                .fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
                .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE }).width('100%')
            }
          } else {
            InfoBanner({ text: T('can_t_reach_the_hosts_extension') + this.error, tone: 'error' })
          }
          this.actionRow(T('retry'))
          Row() {
            Text(T('not_installed_yet')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
            Blank()
            Text(this.showInstall ? '▴' : '▾').fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
          }
          .width('100%')
          .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE + Space.XS, top: Space.L, bottom: Space.S })
          .onClick(() => {
            this.showInstall = !this.showInstall;
          })
          if (this.showInstall) {
            CompanionInstallGuide({ modules: this.modules })
          }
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

/** 错误文字是不是「零字节关闭 → 可能未安装或未运行」（拉群弹层等用）。 */
export function isSilentAbsent(error: string): boolean {
  return gateErrorCode(error) === SILENT_ABSENT_CODE;
}

/** 错误文字是不是「装过但没在运行」（1.1.2）。 */
export function isNotRunning(error: string): boolean {
  return gateErrorCode(error) === NOT_RUNNING_CODE;
}

/** 页面判断是否需要显示 CompanionGate（非 ready 都显示）。 */
export function gateVisible(phase: CompanionPhase): boolean {
  return phase !== 'ready';
}
