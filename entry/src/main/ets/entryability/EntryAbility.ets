import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import UIAbility from '@ohos.app.ability.UIAbility';
import Want from '@ohos.app.ability.Want';
import window from '@ohos.window';
import hilog from '@ohos.hilog';
import { KeyboardAvoidMode } from '@kit.ArkUI';
import { loadAndApplyLanguage, loadAndApplyTheme } from '../common/Theme';
import { applyLanguage, LANG_SYSTEM } from '../common/I18n';
import { ApprovalHub } from '../common/ApprovalHub';
import { KEY_APP_FOREGROUND } from '../common/Design';

const DOMAIN: number = 0x0000;
const TAG: string = 'DshClient';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onCreate');
    // 外观设置（亮/暗/跟随系统）尽早应用，避免首屏先按相反主题画一帧。
    void loadAndApplyTheme(this.context);
    // 界面语言：先按跟随系统装好资源管理器，首页加载前再按设置覆盖（见 onWindowStageCreate）。
    applyLanguage(this.context, LANG_SYSTEM);
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onDestroy');
  }

  private hub: ApprovalHub | null = null;

  onWindowStageCreate(windowStage: window.WindowStage): void {
    loadAndApplyLanguage(this.context).catch(() => {
      // 读设置失败：保持跟随系统
    }).finally(() => {
      this.loadIndex(windowStage);
    });
  }

  private loadIndex(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err) => {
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
        this.hub = new ApprovalHub(this.context, windowStage.getMainWindowSync().getUIContext());
        if (AppStorage.get<boolean>(KEY_APP_FOREGROUND) !== false) {
          this.hub.start();
        }
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'approval hub init failed');
      }
    });
  }

  onWindowStageDestroy(): void {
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
