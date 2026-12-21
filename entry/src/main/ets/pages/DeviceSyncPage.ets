/**
 * 换机同步（1.0.6 同步安卓版 DeviceSyncScreen，此前鸿蒙缺失）。
 * 偏好导出/导入：主题、通知开关、宿主名/实例号、收藏计数——不含任何凭据与收藏正文。
 * 导出为文本（复制到剪贴板，新机粘贴导入；安卓版是二维码，鸿蒙无 QR 生成库时用文本等价）。
 * 同步券：POST /sync/tickets 申领一次性券（10 分钟），文本展示可复制，新机配对时使用。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import pasteboard from '@ohos.pasteboard';
import { API_PREFIX, ApiClient } from '../common/ApiClient';
import { ApiError, DeviceIdentity, HostSession } from '../common/Models';
import {
  getSetting, loadHostSession, loadOrCreateDeviceIdentity, putSetting, saveHostSession
} from '../common/Store';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { loadFavorites } from '../common/Favorites';
import { applyThemeMode, SETTING_THEME } from '../common/Theme';
import { copyText } from '../common/Util';

@Entry
@Component
struct DeviceSyncPage {
  @State exportText: string = '';
  @State importText: string = '';
  @State ticketText: string = '';
  @State busy: boolean = false;
  private client: ApiClient | null = null;
  private hostName: string = '';
  private instanceId: string = '';

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const ctx = this.ctx();
    const session: HostSession | null = await loadHostSession(ctx);
    if (!session) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    this.hostName = session.hostName;
    this.instanceId = session.instanceId;
    const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, 'HarmonyOS 手机');
    this.client = new ApiClient(ctx, session, identity, (s: HostSession) => {
      void saveHostSession(ctx, s);
    });
    await this.buildExport();
  }

  async buildExport(): Promise<void> {
    const ctx = this.ctx();
    const theme: string = await getSetting(ctx, SETTING_THEME, 'system');
    const notify: string = await getSetting(ctx, 'notify', '1');
    const favs = await loadFavorites(ctx);
    const payload: Record<string, Object> = {
      'type': 'dsh-device-sync',
      'version': 1,
      'theme': theme,
      'notify': notify,
      'hostName': this.hostName,
      'instanceId': this.instanceId,
      'favoritesCount': favs.length
    };
    this.exportText = JSON.stringify(payload);
  }

  async applyImport(text: string): Promise<void> {
    try {
      const o: Record<string, Object> = JSON.parse(text) as Record<string, Object>;
      if (o['type'] !== 'dsh-device-sync') {
        promptAction.showToast({ message: '这不是换机同步文本' });
        return;
      }
      const ctx = this.ctx();
      const theme: Object | undefined = o['theme'];
      if (typeof theme === 'string') {
        await putSetting(ctx, SETTING_THEME, theme);
        applyThemeMode(ctx, theme);
      }
      const notify: Object | undefined = o['notify'];
      if (typeof notify === 'string') {
        await putSetting(ctx, 'notify', notify);
      }
      promptAction.showToast({ message: '偏好已导入（主题/通知）。宿主配对仍需扫码，不带凭据。' });
      await this.buildExport();
    } catch (e) {
      promptAction.showToast({ message: '导入失败：文本不是有效的同步 JSON' });
    }
  }

  async importFromClipboard(): Promise<void> {
    try {
      const board: pasteboard.SystemPasteboard = pasteboard.getSystemPasteboard();
      const data: pasteboard.PasteData = await board.getData();
      await this.applyImport(data.getPrimaryText());
    } catch (e) {
      promptAction.showToast({ message: '读剪贴板失败，可手动粘贴到下方输入框' });
    }
  }

  async claimTicket(): Promise<void> {
    if (!this.client || this.busy) {
      return;
    }
    this.busy = true;
    try {
      const r: Record<string, Object> = await this.client.request<Record<string, Object>>(
        'POST', API_PREFIX + '/sync/tickets', { body: { 'count': 1 } });
const tickets: Object | undefined = r['tickets'];
      let ticketText: string = JSON.stringify(r);
      if (Array.isArray(tickets) && tickets.length > 0) {
        const first: Record<string, Object> = tickets[0] as Record<string, Object>;
        const payload: Record<string, Object> = { 'type': 'dsh-sync-ticket' };
        if (r['host'] !== undefined) {
          payload['host'] = r['host'];
        }
        if (first['ticket'] !== undefined) {
          payload['ticket'] = first['ticket'];
        }
        if (first['ticketId'] !== undefined) {
          payload['ticketId'] = first['ticketId'];
        }
        ticketText = JSON.stringify(payload);
      }
      this.ticketText = ticketText;
      promptAction.showToast({ message: '同步券已申领，10 分钟内有效' });
    } catch (e) {
      promptAction.showToast({
        message: e instanceof ApiError ? e.userText() : '申领失败（老宿主可能没有同步券）'
      });
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column() {
      Row() {
        Text('‹').fontSize(28).fontColor($r('app.color.text_primary'))
          .width(Size.ICON_HIT).height(Size.ICON_HIT).textAlign(TextAlign.Center)
          .onClick(() => { router.back(); })
        Text('换机同步').fontSize(FontSize.HEADER).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary')).layoutWeight(1)
      }
      .width('100%').height(Size.HEADER).padding({ left: Space.XS, right: Space.S })

      Scroll() {
        Column() {
          Text('导出偏好（不含凭据）').fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary')).width('100%')
          Text('主题、通知开关、宿主名与收藏计数。新机装好 App 后在「导入」粘贴即可；宿主配对仍走扫码，凭据不进同步文本。')
            .fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary'))
            .width('100%').margin({ top: Space.XS, bottom: Space.S })
          Text(this.exportText).fontSize(FontSize.SECTION).fontColor($r('app.color.text_primary'))
            .width('100%').padding(Space.M)
            .backgroundColor($r('app.color.surface_raised')).borderRadius(Radius.GROUP)
          Text('复制导出文本').fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
            .padding(Space.M)
            .onClick(() => { copyText(this.exportText, '导出文本已复制'); })

          Text('导入偏好').fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary')).width('100%').margin({ top: Space.L })
          TextArea({ placeholder: '粘贴旧机的同步文本', text: this.importText })
            .height(110).backgroundColor($r('app.color.field')).borderRadius(Radius.CONTROL)
            .margin({ top: Space.S })
            .onChange((v: string) => { this.importText = v; })
          Row() {
            Text('从剪贴板导入').fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
              .padding(Space.M)
              .onClick(() => { void this.importFromClipboard(); })
            Text('应用上方文本').fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
              .padding(Space.M)
              .onClick(() => { void this.applyImport(this.importText); })
          }
          .width('100%')

          Text('一次性同步券').fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary')).width('100%').margin({ top: Space.L })
          Text('给新机申领入场券（10 分钟有效）。券文本不要发给别人。')
            .fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary'))
            .width('100%').margin({ top: Space.XS, bottom: Space.S })
          Text(this.busy ? '申领中…' : '申领同步券')
            .fontSize(FontSize.COMPACT).fontColor($r('app.color.text_on_accent'))
            .padding({ left: Space.XL, right: Space.XL, top: Space.M, bottom: Space.M })
            .backgroundColor($r('app.color.accent')).borderRadius(Radius.CHIP)
            .onClick(() => { void this.claimTicket(); })
          if (this.ticketText) {
            Text(this.ticketText).fontSize(FontSize.SECTION).fontColor($r('app.color.text_primary'))
              .width('100%').padding(Space.M).margin({ top: Space.S })
              .backgroundColor($r('app.color.surface_raised')).borderRadius(Radius.GROUP)
            Text('复制同步券').fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
              .padding(Space.M)
              .onClick(() => { copyText(this.ticketText, '同步券已复制'); })
          }
        }
        .width('100%').padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.XL })
        .alignItems(HorizontalAlign.Start)
      }
      .layoutWeight(1).width('100%')
    }
    .width('100%').height('100%').backgroundColor($r('app.color.bg_subtle'))
  }
}
