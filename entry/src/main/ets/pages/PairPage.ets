/**
 * 配对页（协议 v2）。
 *
 * 两种入口，共用同一条解析/配对路径：
 *  1. 扫码：ScanKit 扫电脑面板上的二维码（原文 dshpair://v1?data=…）。
 *  2. 粘贴邀请原文：电脑面板/终端能复制出同一串文本时用这个（比如用电脑摄像头
 *     反扫不方便、或二维码是别人转发的截图文字）。
 *
 * 为什么没有「手输六位码」：v1 六位码是旧二维码形状，契约明确说新客户端不应再
 * 实现（§1.2）；新码的手输形状会被宿主以 legacy-pairing-retired 拒绝。
 *
 * 配对成功后立刻用新凭据真打一发 GET /status（全信封往返）验证可用，再进列表页——
 * 存下凭据 ≠ 能用，必须验过才算配上（知识库口径：credential 段之后还有 verify）。
 *
 * 多宿主：配对成功的新宿主按 instanceId upsert 进已配对列表并设为当前，
 * 已配对的其它电脑原样保留、不被覆盖。从设置「配对另一台电脑」进来时可返回取消。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { scanBarcode, scanCore } from '@kit.ScanKit';
// 注意：ScanOptions 在 scanBarcode 命名空间下，不在 scanCore 下
import { ApiClient } from '../common/ApiClient';
import { ApiError, DeviceIdentity, HostSession, PairInvite } from '../common/Models';
import { candidatesOf, pairWithInvite, parseInvite, parseSyncTicket } from '../common/Pairing';
import { isDeviceSyncText } from '../common/DeviceSync';
import { listHostSessions, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { runE2eeSelfTest, SelfTestStep } from '../common/E2eeSelfTest';
import { T, TF } from '../common/I18n';

const DEVICE_DISPLAY_NAME: string = T('device_name_harmonyos_phone');

@Entry
@Component
struct PairPage {
  @State inviteText: string = '';
  @State busy: boolean = false;
  @State statusText: string = '';
  @State selfTestLines: string[] = [];
  /** 栈里还有上一页（从设置进来配对另一台/重新配对）时给返回入口。 */
  @State canGoBack: boolean = false;
  /** 本机已有已配对宿主：这次是再配一台，文案与首次配对区分。 */
  @State addingAnother: boolean = false;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    try {
      this.canGoBack = router.getState().index > 0;
    } catch (e) {
      this.canGoBack = false;
    }
    const hosts: HostSession[] = await listHostSessions(this.ctx());
    this.addingAnother = hosts.length > 0;
  }

  async startScan(): Promise<void> {
    try {
      const options: scanBarcode.ScanOptions = {
        scanTypes: [scanCore.ScanType.QR_CODE],
        enableMultiMode: true,
        enableAlbum: true
      };
      const result: scanBarcode.ScanResult = await scanBarcode.startScanForResult(this.ctx(), options);
      if (result && result.originalValue) {
        await this.doPair(result.originalValue);
      }
    } catch (e) {
      const err = e as Error;
      this.statusText = T('scan_not_finished') + (err.message ? err.message : JSON.stringify(e));
    }
  }

  async doPair(raw: string): Promise<void> {
    if (this.busy) {
      return;
    }
    // 1.1.1：扫到的是旧手机导出的换机同步码 → 不报「不是配对二维码」，转到换机同步并预填
    if (isDeviceSyncText(raw)) {
      this.statusText = T('pair_got_device_sync');
      router.pushUrl({ url: 'pages/DeviceSyncPage', params: { 'importText': raw.trim() } });
      return;
    }
    this.busy = true;
    this.statusText = T('reading_the_qr_code');
    try {
      const ticketInvite: PairInvite | null = parseSyncTicket(raw);
      const invite: PairInvite = ticketInvite ? ticketInvite : parseInvite(raw);
      const names: string[] = candidatesOf(invite).map((c) => c.url);
      this.statusText = TF('found_computer_with_candidate', invite.name ? invite.name : invite.instanceId, names.length);
      const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(this.ctx(), DEVICE_DISPLAY_NAME);
      const session: HostSession = await pairWithInvite(invite, identity.deviceKey, identity.keyId,
        identity.deviceName);
      // upsert 并设为当前：已配对的其它电脑保留不动（同 instanceId 重配则原地更新）。
      await saveHostSession(this.ctx(), session, true);
      // 凭据真验一发：全信封打 /status，能解回来才算配对完成。
      this.statusText = T('paired_verifying_credential');
      const client = new ApiClient(this.ctx(), session, identity, (s: HostSession) => {
        void saveHostSession(this.ctx(), s);
      });
      await client.getStatus();
      promptAction.showToast({ message: T('paired') });
      // 配对完成默认进「概览」（1.1.0，对齐安卓）；清栈，避免返回又回到配对页 / 旧宿主页面
      router.clear();
      router.replaceUrl({ url: 'pages/HomePage' });
    } catch (e) {
      if (e instanceof ApiError) {
        this.statusText = e.userText();
      } else {
        this.statusText = T('pairing_failed') + (e as Error).message;
      }
    } finally {
      this.busy = false;
    }
  }

  async runSelfTest(): Promise<void> {
    this.selfTestLines = [T('running_self_test')];
    try {
      const steps: SelfTestStep[] = await runE2eeSelfTest();
      this.selfTestLines = steps.map((s: SelfTestStep) => s.ok ? TF('passed', s.name) : TF('failed_2', s.name, s.detail));
      const bad: SelfTestStep | undefined = steps.find((s: SelfTestStep) => !s.ok);
      if (bad) {
        this.selfTestLines.push(T('actual_value_of_the_first_failure') + bad.detail);
      }
    } catch (e) {
      this.selfTestLines = [T('self_test_error') + (e as Error).message];
    }
  }

  build() {
    Scroll() {
      Column() {
        if (this.canGoBack) {
          Text(T('back_3'))
            .fontSize(16)
            .fontColor($r('app.color.text_primary'))
            .width('100%')
            .margin({ top: 16 })
            .onClick(() => {
              router.back();
            })
        }
        Text(this.addingAnother ? T('pair_another_computer') : T('connect_your_computer'))
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .margin({ top: 24, bottom: 8 })
        Text(this.addingAnother ?
          T('open_mobile_pairing_on_the_dsh') :
          T('open_mobile_pairing_on_the_dsh_2'))
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
          .margin({ bottom: 8 })
        // 1.1.1 合规：首次连接处提示使用已备案大模型
        Text(T('model_filed_hint'))
          .fontSize(12)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ bottom: 20 })

        Button(this.busy ? T('working') : T('scan_to_pair'))
          .width('100%')
          .height(48)
          .enabled(!this.busy)
          .onClick(() => {
            void this.startScan();
          })

        Text(T('or_paste_the_invite_text_the_whole'))
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
          .margin({ top: 24, bottom: 8 })
        TextArea({ placeholder: 'dshpair://v1?data=…', text: this.inviteText })
          .width('100%')
          .height(110)
          .onChange((v: string) => {
            this.inviteText = v;
          })
        Button(T('pair_with_pasted_text'))
          .width('100%')
          .height(44)
          .margin({ top: 10 })
          .enabled(!this.busy && this.inviteText.trim().length > 0)
          .onClick(() => {
            void this.doPair(this.inviteText);
          })

        if (this.statusText) {
          Text(this.statusText)
            .fontSize(14)
            .fontColor($r('app.color.danger'))
            .margin({ top: 18 })
        }

        Text(T('wg_entry_pair'))
          .fontSize(14)
          .fontColor($r('app.color.accent'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .margin({ top: 20 })
          .onClick(() => {
            router.pushUrl({ url: 'pages/WelcomeGuidePage' });
          })

        // 1.1.1：未配对的新手机也能从这里进换机同步，导入旧手机的偏好
        Text(T('pair_open_device_sync'))
          .fontSize(14)
          .fontColor($r('app.color.accent'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .margin({ top: 12 })
          .onClick(() => {
            router.pushUrl({ url: 'pages/DeviceSyncPage' });
          })

        Divider().margin({ top: 20, bottom: 12 })
        Button(T('protocol_self_test_run_before'))
          .width('100%')
          .height(40)
          .onClick(() => {
            void this.runSelfTest();
          })
        ForEach(this.selfTestLines, (line: string) => {
          Text(line)
            .fontSize(12)
            .fontColor($r('app.color.text_primary'))
            .margin({ top: 4 })
        }, (line: string) => line)
      }
      .width('100%')
      .padding({ left: 20, right: 20, bottom: 32 })
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
  }
}
