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
import { candidatesOf, pairWithInvite, parseInvite } from '../common/Pairing';
import { listHostSessions, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { runE2eeSelfTest, SelfTestStep } from '../common/E2eeSelfTest';

const DEVICE_DISPLAY_NAME: string = 'HarmonyOS 手机';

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
      this.statusText = '扫码未完成：' + (err.message ? err.message : JSON.stringify(e));
    }
  }

  async doPair(raw: string): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.statusText = '正在解析二维码…';
    try {
      const invite: PairInvite = parseInvite(raw);
      const names: string[] = candidatesOf(invite).map((c) => c.url);
      this.statusText = `已识别电脑「${invite.name ? invite.name : invite.instanceId}」，候选地址 ${names.length} 条，正在配对…`;
      const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(this.ctx(), DEVICE_DISPLAY_NAME);
      const session: HostSession = await pairWithInvite(invite, identity.deviceKey, identity.keyId,
        identity.deviceName);
      // upsert 并设为当前：已配对的其它电脑保留不动（同 instanceId 重配则原地更新）。
      await saveHostSession(this.ctx(), session, true);
      // 凭据真验一发：全信封打 /status，能解回来才算配对完成。
      this.statusText = '配对成功，正在验证凭据…';
      const client = new ApiClient(this.ctx(), session, identity, (s: HostSession) => {
        void saveHostSession(this.ctx(), s);
      });
      await client.getStatus();
      promptAction.showToast({ message: '配对成功' });
      router.replaceUrl({ url: 'pages/SessionListPage' });
    } catch (e) {
      if (e instanceof ApiError) {
        this.statusText = e.userText();
      } else {
        this.statusText = '配对失败：' + (e as Error).message;
      }
    } finally {
      this.busy = false;
    }
  }

  async runSelfTest(): Promise<void> {
    this.selfTestLines = ['自检运行中…'];
    try {
      const steps: SelfTestStep[] = await runE2eeSelfTest();
      this.selfTestLines = steps.map((s: SelfTestStep) => s.ok ? `通过 · ${s.name}` : `失败 · ${s.name}：${s.detail}`);
      const bad: SelfTestStep | undefined = steps.find((s: SelfTestStep) => !s.ok);
      if (bad) {
        this.selfTestLines.push('首个失败项的实际值：' + bad.detail);
      }
    } catch (e) {
      this.selfTestLines = ['自检异常：' + (e as Error).message];
    }
  }

  build() {
    Scroll() {
      Column() {
        if (this.canGoBack) {
          Text('‹ 返回')
            .fontSize(16)
            .fontColor($r('app.color.text_primary'))
            .width('100%')
            .margin({ top: 16 })
            .onClick(() => {
              router.back();
            })
        }
        Text(this.addingAnother ? '配对另一台电脑' : '连接你的电脑')
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .margin({ top: 24, bottom: 8 })
        Text(this.addingAnother ?
          '在另一台电脑的 DSH 插件页打开「移动端配对」，扫一扫二维码即可。配对成功后它会加入已配对列表并成为当前电脑，原来配对的电脑保留不动。' :
          '在电脑的 DSH 插件页打开「移动端配对」，扫一扫二维码即可。本机与电脑不在同一 Wi-Fi 时会走中转（只转发密文）。')
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
          .margin({ bottom: 20 })

        Button(this.busy ? '处理中…' : '扫码配对')
          .width('100%')
          .height(48)
          .enabled(!this.busy)
          .onClick(() => {
            void this.startScan();
          })

        Text('或粘贴邀请原文（dshpair:// 开头的一整串）')
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
          .margin({ top: 24, bottom: 8 })
        TextArea({ placeholder: 'dshpair://v1?data=…', text: this.inviteText })
          .width('100%')
          .height(110)
          .onChange((v: string) => {
            this.inviteText = v;
          })
        Button('用粘贴的内容配对')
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

        Divider().margin({ top: 28, bottom: 12 })
        Button('协议自检（联调前先跑）')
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
    .backgroundColor($r('app.color.bg'))
  }
}
