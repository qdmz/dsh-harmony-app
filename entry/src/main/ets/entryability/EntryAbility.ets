import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import UIAbility from '@ohos.app.ability.UIAbility';
import Want from '@ohos.app.ability.Want';
import window from '@ohos.window';
import hilog from '@ohos.hilog';
import { KeyboardAvoidMode } from '@kit.ArkUI';
import { systemShare } from '@kit.ShareKit';
import fs from '@ohos.file.fs';
import { utf8Decode } from '../common/Bytes';
import { loadAndApplyLanguage, loadAndApplyTheme } from '../common/Theme';
import { applyLanguage, LANG_SYSTEM } from '../common/I18n';
import { ApprovalHub } from '../common/ApprovalHub';
import { KEY_APP_FOREGROUND } from '../common/Design';

const DOMAIN: number = 0x0000;
const TAG: string = 'DshClient';
/** 系统分享暂存文字的 AppStorage 键，与 pages/ClipHelpPage.ets 的 KEY_PENDING_SHARE_TEXT 一致。 */
const KEY_PENDING_SHARE_TEXT: string = 'dsh_pending_share_text';
const ACTION_SEND_DATA: string = 'ohos.want.action.sendData';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onCreate');
    // 外观设置（亮/暗/跟随系统）尽早应用，避免首屏先按相反主题画一帧。
    void loadAndApplyTheme(this.context);
    // 界面语言：先按跟随系统装好资源管理器，首页加载前再按设置覆盖（见 onWindowStageCreate）。
    applyLanguage(this.context, LANG_SYSTEM);
    // 系统分享接收（1.0.9）：module.json5 声明 sendData+general.text 后，
    // 其它 App 分享文字/链接到 DSH 会以该 action 拉起本 Ability（冷启动走这里）。
    this.shareReady = this.captureShare(want);
  }

  /** App 已在后台时被系统分享再次拉起走这里（不触发 onCreate）。 */
  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    void this.captureShare(want).then(() => {
      if (this.shareLaunch && this.stage) {
        // 热启动分享：重载到划词页承接文字（会重置当前页面栈，见汇报说明）。
        this.loadIndex(this.stage);
      }
    });
  }

  private stage: window.WindowStage | null = null;
  private shareLaunch: boolean = false;
  private shareReady: Promise<void> = Promise.resolve();

  /**
   * 解析分享 Want：文本/链接记录取 content；文本文件记录（只有 uri）尝试
   * 按 UTF-8 读前 64KB。结果暂存 AppStorage 交 ClipHelpPage 消费；
   * 解析失败不崩、也不假装收到（shareLaunch 仍为 true，进划词页手动粘贴）。
   */
  private async captureShare(want: Want): Promise<void> {
    if (!want || want.action !== ACTION_SEND_DATA) {
      return;
    }
    this.shareLaunch = true;
    try {
      const data: systemShare.SharedData = await systemShare.getSharedData(want);
      const parts: string[] = [];
      const records: systemShare.SharedRecord[] = data.getRecords();
      for (let i = 0; i < records.length; i++) {
        const record: systemShare.SharedRecord = records[i];
        if (record.content && record.content.trim()) {
          parts.push(record.content.trim());
        } else if (record.uri) {
          const text: string = this.readSharedTextFile(record.uri);
          if (text) {
            parts.push(text);
          } else if (record.title) {
            parts.push(record.title);
          }
        }
      }
      if (parts.length > 0) {
        AppStorage.setOrCreate<string>(KEY_PENDING_SHARE_TEXT, parts.join('\n\n'));
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'captureShare failed');
    }
  }

  private readSharedTextFile(uri: string): string {
    try {
      const file: fs.File = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      try {
        const stat: fs.Stat = fs.statSync(file.fd);
        const size: number = Math.min(stat.size, 65536);
        if (size <= 0) {
          return '';
        }
        const bytes: Uint8Array = new Uint8Array(size);
        const read: number = fs.readSync(file.fd, bytes.buffer, { offset: 0, length: size });
        return utf8Decode(bytes.subarray(0, read)).trim();
      } finally {
        fs.closeSync(file);
      }
    } catch (e) {
      return '';
    }
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onDestroy');
  }

  private hub: ApprovalHub | null = null;

  onWindowStageCreate(windowStage: window.WindowStage): void {
    this.stage = windowStage;
    loadAndApplyLanguage(this.context).catch(() => {
      // 读设置失败：保持跟随系统
    }).finally(() => {
      // 分享冷启动时等分享文字解析完再落页，避免 ClipHelpPage 读到空暂存。
      void this.shareReady.then(() => {
        this.loadIndex(windowStage);
      });
    });
  }

  private loadIndex(windowStage: window.WindowStage): void {
    // 一律先落首页过隐私同意门（1.0.10）：分享暂存文字由 Index 同意后
    // 转划词页承接，未同意前不进任何功能页、不申请敏感权限。
    const startPage: string = 'pages/Index';
    this.shareLaunch = false;
    windowStage.loadContent(startPage, (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      // 软键盘弹出时压缩页面高度（而不是整体上推），聊天输入栏始终贴在键盘上沿。
      try {
        windowStage.getMainWindowSync().getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'setKeyboardAvoidMode failed');
      }
      // 全局审批弹窗：任何页面都能收到电脑上的审批请求（App 在前台时）。
      try {
        // 热启动分享会再次 loadContent，避免重复建审批 hub。
        if (!this.hub) {
          this.hub = new ApprovalHub(this.context, windowStage.getMainWindowSync().getUIContext());
        }
        if (AppStorage.get<boolean>(KEY_APP_FOREGROUND) !== false) {
          this.hub.start();
        }
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'approval hub init failed');
      }
    });
  }

  onWindowStageDestroy(): void {
    this.stage = null;
    if (this.hub) {
      this.hub.stop();
      this.hub = null;
    }
  }

  onForeground(): void {
    AppStorage.setOrCreate<boolean>(KEY_APP_FOREGROUND, true);
    if (this.hub) {
      this.hub.start();
    }
  }

  onBackground(): void {
    AppStorage.setOrCreate<boolean>(KEY_APP_FOREGROUND, false);
    if (this.hub) {
      this.hub.stop();
    }
  }
}
