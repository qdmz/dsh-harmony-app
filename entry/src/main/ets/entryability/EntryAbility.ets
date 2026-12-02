import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import UIAbility from '@ohos.app.ability.UIAbility';
import Want from '@ohos.app.ability.Want';
import window from '@ohos.window';
import hilog from '@ohos.hilog';
import { KeyboardAvoidMode } from '@kit.ArkUI';
import { loadAndApplyTheme } from '../common/Theme';
import { KEY_APP_FOREGROUND } from '../common/Design';

const DOMAIN: number = 0x0000;
const TAG: string = 'DshClient';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onCreate');
    // 外观设置（亮/暗/跟随系统）尽早应用，避免首屏先按相反主题画一帧。
    void loadAndApplyTheme(this.context);
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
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
    });
  }

  onWindowStageDestroy(): void {
  }

  onForeground(): void {
    AppStorage.setOrCreate<boolean>(KEY_APP_FOREGROUND, true);
  }

  onBackground(): void {
    AppStorage.setOrCreate<boolean>(KEY_APP_FOREGROUND, false);
  }
}
