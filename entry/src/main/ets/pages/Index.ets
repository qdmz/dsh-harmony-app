/**
 * 启动分发页：本机存有当前宿主会话（已配对至少一台，含旧版单宿主迁移）→ 概览（1.1.0 起，对齐安卓）；
 * 没有 → 首次（没看过引导）进新手引导，否则配对页。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import { getSetting, listHostSessions, loadHostSession } from '../common/Store';
import { SETTING_GUIDE_SEEN, guideShouldAutoShow } from '../common/Onboarding';
import { HostSession } from '../common/Models';
import { T } from '../common/I18n';

@Entry
@Component
struct Index {
  @State hint: string = T('opening');

  async aboutToAppear(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    const session: HostSession | null = await loadHostSession(ctx);
    if (session && session.credential) {
      router.replaceUrl({ url: 'pages/HomePage' });
    } else {
      // 首次启动（没有已配对电脑、没看过引导）先进新手引导（与安卓 1.1.4 对齐），看完 / 跳过进配对页
      let seen: string = '';
      let hostCount: number = 0;
      try {
        seen = await getSetting(ctx, SETTING_GUIDE_SEEN, '');
        hostCount = (await listHostSessions(ctx)).length;
      } catch (e) {
        seen = '1';
      }
      router.replaceUrl({ url: guideShouldAutoShow(hostCount, seen) ? 'pages/WelcomeGuidePage' : 'pages/PairPage' });
    }
  }

  build() {
    Column() {
      Text(T('dsh_mobile'))
        .fontSize(22)
        .fontWeight(FontWeight.Bold)
      Text(this.hint)
        .fontSize(14)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 8 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }
}
