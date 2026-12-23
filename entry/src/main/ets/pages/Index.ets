/**
 * 启动分发页：先过隐私同意门（首次启动弹窗展示要点 + 完整政策链接，
 * 同意前不进入配对/会话、不申请敏感权限）；同意后本机存有当前宿主会话
 * → 会话列表，没有 → 配对页；系统分享暂存文字待消费时 → 划词页。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import { loadHostSession } from '../common/Store';
import { HostSession } from '../common/Models';
import { PRIVACY_POLICY_URL, hasPrivacyConsent, recordPrivacyConsent } from '../common/Privacy';
import { openLinkOrCopy } from '../common/Util';
import { T } from '../common/I18n';

/** 与 EntryAbility / ClipHelpPage 的 KEY_PENDING_SHARE_TEXT 一致。 */
const KEY_PENDING_SHARE_TEXT: string = 'dsh_pending_share_text';

@Entry
@Component
struct Index {
  @State hint: string = T('opening');
  @State showPrivacy: boolean = false;
  @State declined: boolean = false;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const ctx = this.ctx();
    if (!(await hasPrivacyConsent(ctx))) {
      this.showPrivacy = true;
      return;
    }
    await this.routeOnward();
  }

  private async routeOnward(): Promise<void> {
    const ctx = this.ctx();
    const pending: string | undefined = AppStorage.get<string>(KEY_PENDING_SHARE_TEXT);
    if (pending && pending.trim()) {
      router.replaceUrl({ url: 'pages/ClipHelpPage' });
      return;
    }
    const session: HostSession | null = await loadHostSession(ctx);
    if (session && session.credential) {
      router.replaceUrl({ url: 'pages/SessionListPage' });
    } else {
      router.replaceUrl({ url: 'pages/PairPage' });
    }
  }

  private async agree(): Promise<void> {
    await recordPrivacyConsent(this.ctx());
    this.showPrivacy = false;
    await this.routeOnward();
  }

  @Builder
  privacyPoint(text: string) {
    Row() {
      Text('•').fontSize(15).fontColor($r('app.color.accent')).margin({ right: 8 })
      Text(text).fontSize(14).fontColor($r('app.color.text_primary')).layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .margin({ top: 10 })
  }

  build() {
    Stack() {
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

      if (this.showPrivacy) {
        Column() {
          Column() {
            Text(T('privacy_title'))
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
            Text(T('privacy_intro'))
              .fontSize(14)
              .fontColor($r('app.color.text_secondary'))
              .margin({ top: 10 })
            this.privacyPoint(T('privacy_point_permissions'))
            this.privacyPoint(T('privacy_point_e2ee'))
            this.privacyPoint(T('privacy_point_no_collect'))
            this.privacyPoint(T('privacy_point_local'))
            Text(T('privacy_view_full'))
              .fontSize(14)
              .fontColor($r('app.color.accent'))
              .margin({ top: 16 })
              .onClick(() => {
                openLinkOrCopy(this.ctx(), PRIVACY_POLICY_URL);
              })
            if (this.declined) {
              Text(T('privacy_decline_note'))
                .fontSize(13)
                .fontColor($r('app.color.danger'))
                .margin({ top: 12 })
            }
            Row() {
              Text(T('privacy_decline'))
                .fontSize(15)
                .fontColor($r('app.color.text_secondary'))
                .textAlign(TextAlign.Center)
                .layoutWeight(1)
                .padding({ top: 12, bottom: 12 })
                .borderRadius(24)
                .backgroundColor($r('app.color.field'))
                .onClick(() => {
                  this.declined = true;
                })
              Text(T('privacy_agree'))
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_on_accent'))
                .textAlign(TextAlign.Center)
                .layoutWeight(1)
                .padding({ top: 12, bottom: 12 })
                .borderRadius(24)
                .backgroundColor($r('app.color.accent'))
                .margin({ left: 12 })
                .onClick(() => {
                  void this.agree();
                })
            }
            .width('100%')
            .margin({ top: 20 })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(24)
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(24)
        }
        .width('100%')
        .height('100%')
        .padding({ left: 20, right: 20 })
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.bg_subtle'))
      }
    }
    .width('100%')
    .height('100%')
  }
}
