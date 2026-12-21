/**
 * 划词入口（1.0.9，对照安卓 ClipHelpScreen + ProcessTextActivity）。
 *
 * 平台实情（如实写明，不假装等价）：安卓的系统选字菜单入口
 * （ACTION_PROCESS_TEXT）在鸿蒙手机上没有对应物——鸿蒙「划词服务」
 * （SelectionExtensionAbility）自 API 24 起提供，且官方约束为仅支持
 * 外接键盘鼠标的 2in1 设备、触屏选字不支持；本项目 SDK 23、面向
 * 手机/平板，用不了。所以鸿蒙侧的等价路径是系统分享接收：EntryAbility
 * 在 module.json5 声明 ohos.want.action.sendData + general.text，
 * 其它 App 分享文字/链接到 DSH 后由 EntryAbility 解析并把文字经
 * AppStorage 交到本页；再加上复制粘贴兜底。
 *
 * 拿到文字后的两个去向与安卓一致：发到新对话（newSession+sendMessage）、
 * 存收藏（Favorites 离线库，带「划词」标签）。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import pasteboard from '@ohos.pasteboard';
import { ApiClient } from '../common/ApiClient';
import { ApiError, WorkspaceRef } from '../common/Models';
import { openClient } from '../common/ClientFactory';
import { getCurrentWorkspace } from '../common/Store';
import { addFavorite, FavoriteItem } from '../common/Favorites';
import { b64urlEncode } from '../common/Bytes';
import { randomBytes } from '../common/E2ee';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { PageHeader } from '../components/Ui';
import { T } from '../common/I18n';
import { NavDrawerOverlay } from '../components/NavDrawer';

/** EntryAbility 分享接收后暂存文字的 AppStorage 键（与 EntryAbility 约定一致）。 */
export const KEY_PENDING_SHARE_TEXT: string = 'dsh_pending_share_text';

interface ClipParams {
  text?: string;
  fromShare?: boolean;
}

@Entry
@Component
struct ClipHelpPage {
  @State showDrawer: boolean = false;
  @State text: string = '';
  @State fromShare: boolean = false;
  @State busy: boolean = false;
  @State noHost: boolean = false;
  private client: ApiClient | null = null;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const params = router.getParams() as ClipParams;
    if (params && params.text) {
      this.text = params.text;
      this.fromShare = params.fromShare === true;
    } else {
      // 系统分享拉起时 EntryAbility 把文字暂存在 AppStorage，取走即清，避免下次进页复活旧文字。
      const pending: string | undefined = AppStorage.get<string>(KEY_PENDING_SHARE_TEXT);
      if (pending) {
        this.text = pending;
        this.fromShare = true;
        AppStorage.setOrCreate<string>(KEY_PENDING_SHARE_TEXT, '');
      }
    }
    this.client = await openClient(this.ctx());
    this.noHost = this.client === null;
  }

  private goBack(): void {
    if (this.fromShare) {
      // 分享冷启动直接落本页，路由栈里没有上一页，回首页而不是 back 到空白。
      router.replaceUrl({ url: 'pages/Index' });
    } else {
      router.back();
    }
  }

  private async pasteFromClipboard(): Promise<void> {
    try {
      const board: pasteboard.SystemPasteboard = pasteboard.getSystemPasteboard();
      const data: pasteboard.PasteData = await board.getData();
      const text: string = data.getPrimaryText();
      if (!text || !text.trim()) {
        promptAction.showToast({ message: T('clip_paste_empty') });
        return;
      }
      this.text = text;
    } catch (e) {
      promptAction.showToast({ message: T('clip_paste_failed') });
    }
  }

  /** 发到新对话：建会话 → 发首条消息 → 进会话页。发送失败也进会话页，方便原样重发。 */
  private async sendToNewSession(): Promise<void> {
    const body: string = this.text.trim();
    if (!body) {
      promptAction.showToast({ message: T('clip_empty') });
      return;
    }
    if (!this.client) {
      promptAction.showToast({ message: T('clip_no_host') });
      return;
    }
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const cur: WorkspaceRef | null = await getCurrentWorkspace(this.ctx());
      const id: string = await this.client.newSession(cur !== null && cur.path ? cur.path : '');
      let sent: boolean = true;
      try {
        await this.client.sendMessage(id, body, b64urlEncode(randomBytes(12)));
      } catch (e) {
        sent = false;
      }
      if (!sent) {
        promptAction.showToast({ message: T('clip_send_failed') });
      }
      router.pushUrl({ url: 'pages/ChatPage', params: { 'sessionId': id, 'title': T('new_session') } });
    } catch (e) {
      promptAction.showToast({
        message: e instanceof ApiError ? e.userText() : T('clip_create_failed')
      });
    } finally {
      this.busy = false;
    }
  }

  private async saveToFavorites(): Promise<void> {
    const body: string = this.text.trim();
    if (!body) {
      promptAction.showToast({ message: T('clip_empty') });
      return;
    }
    const firstLine: string = body.split('\n')[0].trim();
    const item: FavoriteItem = {
      id: 'clip-' + Date.now().toString(),
      title: firstLine.length > 60 ? firstLine.substring(0, 60) : firstLine,
      body: body,
      tags: T('clip_tag'),
      note: '',
      sessionId: '',
      path: '',
      createdAt: Date.now()
    };
    await addFavorite(this.ctx(), item);
    promptAction.showToast({ message: T('clip_saved') });
  }

  @Builder
  wayRow(glyph: string, line: string) {
    Row() {
      Text(glyph)
        .fontSize(FontSize.ROW)
        .fontColor($r('app.color.accent'))
        .width(Size.ICON_HIT)
        .textAlign(TextAlign.Center)
      Text(line)
        .fontSize(FontSize.BODY)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
    }
    .width('100%')
    .padding({ top: Space.XS, bottom: Space.XS })
  }

  @Builder
  actionButton(label: string, primary: boolean, action: () => void) {
    Text(label)
      .fontSize(FontSize.BODY)
      .fontWeight(FontWeight.Medium)
      .fontColor(primary ? $r('app.color.text_on_accent') : $r('app.color.accent'))
      .textAlign(TextAlign.Center)
      .width('100%')
      .height(Size.BUTTON)
      .backgroundColor(primary ? $r('app.color.accent') : $r('app.color.accent_surface'))
      .borderRadius(Radius.PILL)
      .margin({ top: Space.M })
      .onClick(() => {
        action();
      })
  }

  build() {
    Stack() {
    Column() {
      PageHeader({
        showMenu: true, onMenu: () => { this.showDrawer = true; },
        title: T('clip_title'),
        subtitle: T('clip_subtitle'),
        actionText: '',
        onBack: () => {
          this.goBack();
        }
      })

      Scroll() {
        Column() {
          Text('✂')
            .fontSize(40)
            .fontColor($r('app.color.accent'))
            .margin({ top: Space.M, bottom: Space.S })

          if (this.fromShare && this.text) {
            Text(T('clip_from_share'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.success'))
              .width('100%')
              .padding({ bottom: Space.S })
          }

          Text(T('clip_how'))
            .fontSize(FontSize.BODY)
            .fontColor($r('app.color.text_primary'))
            .width('100%')
          this.wayRow('↗', T('clip_way_share'))
          this.wayRow('⧉', T('clip_way_copy'))

          Text(T('clip_then'))
            .fontSize(FontSize.BODY)
            .fontColor($r('app.color.text_primary'))
            .width('100%')
            .margin({ top: Space.M })
          this.wayRow('✓', T('clip_opt_new'))
          this.wayRow('✓', T('clip_opt_fav'))

          TextArea({ placeholder: T('clip_paste_hint'), text: this.text })
            .width('100%')
            .height(140)
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CONTROL)
            .margin({ top: Space.L })
            .onChange((v: string) => {
              this.text = v;
            })

          Row() {
            Text(T('clip_paste_btn'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.accent'))
              .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
              .backgroundColor($r('app.color.field'))
              .borderRadius(Radius.CHIP)
              .margin({ right: Space.XS })
              .onClick(() => {
                void this.pasteFromClipboard();
              })
            Text(T('clear'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.text_secondary'))
              .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
              .backgroundColor($r('app.color.field'))
              .borderRadius(Radius.CHIP)
              .onClick(() => {
                this.text = '';
              })
          }
          .width('100%')
          .margin({ top: Space.S })

          if (this.noHost) {
            Text(T('clip_no_host'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.warning'))
              .width('100%')
              .margin({ top: Space.M })
          }

          this.actionButton(this.busy ? T('clip_sending') : T('clip_send_new'), true, () => {
            void this.sendToNewSession();
          })
          this.actionButton(T('clip_save_fav'), false, () => {
            void this.saveToFavorites();
          })
          this.actionButton(T('clip_open_favorites'), false, () => {
            router.pushUrl({ url: 'pages/FavoritesPage' });
          })
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.XL })
      }
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
      NavDrawerOverlay({ current: 'pages/ClipHelpPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
