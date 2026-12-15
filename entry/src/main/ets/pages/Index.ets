/**
 * 启动分发页：本机存有当前宿主会话（已配对至少一台，含旧版单宿主迁移）→ 会话列表；没有 → 配对页。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import { loadHostSession } from '../common/Store';
import { HostSession } from '../common/Models';

@Entry
@Component
struct Index {
  @State hint: string = '正在打开…';

  async aboutToAppear(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    const session: HostSession | null = await loadHostSession(ctx);
    if (session && session.credential) {
      router.replaceUrl({ url: 'pages/SessionListPage' });
    } else {
      router.replaceUrl({ url: 'pages/PairPage' });
    }
  }

  build() {
    Column() {
      Text('DSH 移动端')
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
