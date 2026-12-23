/**
 * 换机同步（同步安卓版 DeviceSyncScreen）。
 * 偏好导出/导入：主题、通知开关、语言、宿主名/实例号、收藏计数——不含任何凭据与收藏正文。
 * 导出为二维码（ScanKit generateBarcode.createBarcode，官方码图生成，纠错等级 M）
 * + 同步文本（复制粘贴等价）；新机扫码/粘贴/剪贴板导入，兼容安卓版嵌套 prefs 形状
 * 与鸿蒙旧版扁平形状。同步券：POST /sync/tickets 申领一次性券（10 分钟），二维码/文本
 * 展示；消费端在本页扫码或粘贴券文本，走正常 pair（host 概况 + ticket 组装邀请）。
 * 宿主 /pair 靠请求体 ticketId 认同步券（见宿主 pairing.js），pairWithInvite 已转发
 * ticketId；未配对新机在 PairPage 扫券走同一消费逻辑（parseSyncTicket）。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import pasteboard from '@ohos.pasteboard';
import { generateBarcode, scanBarcode, scanCore } from '@kit.ScanKit';
import { image } from '@kit.ImageKit';
import { API_PREFIX, ApiClient } from '../common/ApiClient';
import { ApiError, DeviceIdentity, HostSession, PairInvite } from '../common/Models';
import {
  getSetting, loadHostSession, loadOrCreateDeviceIdentity, putSetting, saveHostSession
} from '../common/Store';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { loadFavorites } from '../common/Favorites';
import { applyThemeMode, saveLanguage, SETTING_THEME } from '../common/Theme';
import { LANG_EN, LANG_SYSTEM, LANG_ZH, SETTING_LANG, T, TF } from '../common/I18n';
import { candidatesOf, pairWithInvite } from '../common/Pairing';
import { copyText } from '../common/Util';
import { SyncHost, SyncPrefs, buildDeviceSync, parseDeviceSync, syncHostLabels } from '../common/DeviceSync';
import { NavDrawerOverlay, NavMenuButton } from '../components/NavDrawer';

/** 本机设备显示名（与 PairPage 同口径，配对时报给宿主，不是界面文案）。 */
const DEVICE_DISPLAY_NAME: string = T('device_name_harmonyos_phone');

/** 同步券组装出的配对邀请：比面板邀请多带 ticketId，宿主靠它从一次性券表取票据。 */
interface SyncTicketInvite extends PairInvite {
  ticketId: string;
}

/** 配对页扫到换机同步码时带过来的预填文本（1.1.1）。 */
interface DeviceSyncParams {
  importText?: string;
}

function strOf(v: Object | undefined): string {
  return typeof v === 'string' ? v : '';
}

function strArrOf(v: Object | undefined): string[] {
  if (!Array.isArray(v)) {
    return [];
  }
  const out: string[] = [];
  for (const x of v as Object[]) {
    if (typeof x === 'string' && x) {
      out.push(x);
    }
  }
  return out;
}

@Entry
@Component
struct DeviceSyncPage {
  @State showDrawer: boolean = false;
  @State exportText: string = '';
  @State importText: string = '';
  @State ticketText: string = '';
  @State busy: boolean = false;
  @State exportQr: image.PixelMap | null = null;
  @State ticketQr: image.PixelMap | null = null;
  @State qrFailed: boolean = false;
  /** 本机已配对宿主（未配对的新手机也能进本页导入偏好，1.1.1）。 */
  @State paired: boolean = false;
  /** 从配对页扫码跳来、已预填导入文本。 */
  @State prefilled: boolean = false;
  private client: ApiClient | null = null;
  private hostName: string = '';
  private instanceId: string = '';

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const ctx = this.ctx();
    let params: DeviceSyncParams | null = null;
    try {
      params = router.getParams() as DeviceSyncParams;
    } catch (e) {
      params = null;
    }
    if (params && typeof params.importText === 'string' && params.importText) {
      this.importText = params.importText;
      this.prefilled = true;
    }
    // 1.1.1：未配对的新手机也留在本页（原来直接跳配对页，新机只能用配对扫码器扫同步码 →「不是配对二维码」）
    const session: HostSession | null = await loadHostSession(ctx);
    if (session) {
      this.paired = true;
      this.hostName = session.hostName;
      this.instanceId = session.instanceId;
      const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, DEVICE_DISPLAY_NAME);
      this.client = new ApiClient(ctx, session, identity, (s: HostSession) => {
        void saveHostSession(ctx, s);
      });
    }
    await this.buildExport();
  }

  aboutToDisappear(): void {
    if (this.exportQr) {
      void this.exportQr.release();
      this.exportQr = null;
    }
    if (this.ticketQr) {
      void this.ticketQr.release();
      this.ticketQr = null;
    }
  }

  /** 官方码图生成（ScanKit generateBarcode）：QR + 纠错 M；失败返回 null，界面回落文本。 */
  async makeQr(text: string): Promise<image.PixelMap | null> {
    if (!text) {
      return null;
    }
    try {
      const options: generateBarcode.CreateOptions = {
        scanType: scanCore.ScanType.QR_CODE,
        width: 720,
        height: 720,
        margin: 2,
        level: generateBarcode.ErrorCorrectionLevel.LEVEL_M
      };
      return await generateBarcode.createBarcode(text, options);
    } catch (e) {
      return null;
    }
  }

  async buildExport(): Promise<void> {
    const ctx = this.ctx();
    const theme: string = await getSetting(ctx, SETTING_THEME, 'system');
    const notify: string = await getSetting(ctx, 'notify', '1');
    const lang: string = await getSetting(ctx, SETTING_LANG, LANG_SYSTEM);
    const favs = await loadFavorites(ctx);
    // v2：只保留 prefs + hosts + favorites（去掉 1.1.0 与 prefs 重复的顶层字段；导入仍兼容旧格式）
    const hosts: SyncHost[] = [];
    if (this.instanceId) {
      const h: SyncHost = { name: this.hostName, instanceId: this.instanceId };
      hosts.push(h);
    }
    const payload: Record<string, Object> = buildDeviceSync(theme, notify === '1', lang, hosts, favs.length);
    this.exportText = JSON.stringify(payload);
    const qr: image.PixelMap | null = await this.makeQr(this.exportText);
    const old: image.PixelMap | null = this.exportQr;
    this.exportQr = qr;
    this.qrFailed = qr === null;
    if (old) {
      void old.release();
    }
  }

  /** 导入偏好（安卓嵌套 prefs 与鸿蒙扁平两种形状都认）。 */
  async applyImport(o: Record<string, Object>): Promise<void> {
    const ctx = this.ctx();
    const p: SyncPrefs = parseDeviceSync(o);
    if (p.theme) {
      await putSetting(ctx, SETTING_THEME, p.theme);
      applyThemeMode(ctx, p.theme);
    }
    if (p.notify) {
      await putSetting(ctx, 'notify', p.notify);
    }
    let lang: string = '';
    if (p.lang === LANG_ZH || p.lang.startsWith('zh')) {
      lang = LANG_ZH;
    } else if (p.lang === LANG_EN || p.lang.startsWith('en')) {
      lang = LANG_EN;
    } else if (p.lang === LANG_SYSTEM) {
      lang = LANG_SYSTEM;
    }
    if (lang) {
      await saveLanguage(ctx, lang);
    }
    const names: string[] = syncHostLabels(p);
    promptAction.showToast({
      message: names.length > 0 ? TF('dsync_imported_hosts', names.join('、')) : T('dsync_imported')
    });
    this.prefilled = false;
    await this.buildExport();
  }

  /** 同步券消费：host 概况 + ticket 组装邀请，走正常 pair 并验活后落盘为当前宿主。 */
  async consumeTicket(o: Record<string, Object>): Promise<void> {
    if (this.busy) {
      return;
    }
    const host: Record<string, Object> =
      (o['host'] && typeof o['host'] === 'object') ? o['host'] as Record<string, Object> : {};
    const ticket: string = strOf(o['ticket']);
    const invite: SyncTicketInvite = {
      type: 'dsh-pair',
      version: 1,
      name: strOf(host['name']),
      instanceId: strOf(host['instanceId']),
      proto: 2,
      ticket: ticket,
      relayUrl: strOf(host['relayUrl']),
      lanUrls: strArrOf(host['lanUrls']),
      ipv6Candidates: strArrOf(host['ipv6Candidates']),
      ticketId: strOf(o['ticketId'])
    };
    if (!invite.instanceId || !/^[A-Za-z0-9_-]{43}$/.test(ticket) ||
      candidatesOf(invite).length === 0) {
      promptAction.showToast({ message: T('dsync_ticket_incomplete') });
      return;
    }
    this.busy = true;
    promptAction.showToast({ message: T('dsync_ticket_pairing') });
    try {
      const ctx = this.ctx();
      const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, DEVICE_DISPLAY_NAME);
      const session: HostSession = await pairWithInvite(invite, identity.deviceKey, identity.keyId,
        identity.deviceName);
      await saveHostSession(ctx, session, true);
      this.hostName = session.hostName ? session.hostName : invite.name as string;
      this.instanceId = session.instanceId;
      this.client = new ApiClient(ctx, session, identity, (s: HostSession) => {
        void saveHostSession(ctx, s);
      });
      await this.client.getStatus();
      promptAction.showToast({
        message: TF('dsync_ticket_paired', this.hostName ? this.hostName : this.instanceId)
      });
      await this.buildExport();
    } catch (e) {
      promptAction.showToast({
        message: TF('dsync_ticket_pair_failed',
          e instanceof ApiError ? e.userText() : (e as Error).message)
      });
    } finally {
      this.busy = false;
    }
  }

  /** 扫码/粘贴/剪贴板共用分发：同步文本、同步券、配对码提示。 */
  async handleImportText(text: string): Promise<void> {
    const raw: string = text.trim();
    if (raw.startsWith('dshpair://')) {
      promptAction.showToast({ message: T('dsync_pair_code_hint') });
      return;
    }
    try {
      const o: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
      if (o['type'] === 'dsh-device-sync') {
        await this.applyImport(o);
      } else if (o['type'] === 'dsh-sync-ticket') {
        await this.consumeTicket(o);
      } else {
        promptAction.showToast({ message: T('dsync_not_sync_text') });
      }
    } catch (e) {
      promptAction.showToast({ message: T('dsync_import_failed') });
    }
  }

  async importFromClipboard(): Promise<void> {
    try {
      const board: pasteboard.SystemPasteboard = pasteboard.getSystemPasteboard();
      const data: pasteboard.PasteData = await board.getData();
      await this.handleImportText(data.getPrimaryText());
    } catch (e) {
      promptAction.showToast({ message: T('dsync_clipboard_failed') });
    }
  }

  /** 扫码导入：复用 PairPage 的 ScanKit 用法。 */
  async startScan(): Promise<void> {
    try {
      const options: scanBarcode.ScanOptions = {
        scanTypes: [scanCore.ScanType.QR_CODE],
        enableMultiMode: true,
        enableAlbum: true
      };
      const result: scanBarcode.ScanResult = await scanBarcode.startScanForResult(this.ctx(), options);
      if (result && result.originalValue) {
        await this.handleImportText(result.originalValue);
      }
    } catch (e) {
      promptAction.showToast({ message: TF('dsync_scan_failed', (e as Error).message) });
    }
  }

  async claimTicket(): Promise<void> {
    if (!this.client) {
      promptAction.showToast({ message: T('dsync_ticket_need_pair') });
      return;
    }
    if (this.busy) {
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
      const qr: image.PixelMap | null = await this.makeQr(ticketText);
      const old: image.PixelMap | null = this.ticketQr;
      this.ticketQr = qr;
      if (old) {
        void old.release();
      }
      promptAction.showToast({ message: T('dsync_ticket_claimed') });
    } catch (e) {
      promptAction.showToast({
        message: e instanceof ApiError ? e.userText() : T('dsync_ticket_claim_failed')
      });
    } finally {
      this.busy = false;
    }
  }

  build() {
    Stack() {
    Column() {
      Row() {
        NavMenuButton({ onTap: () => { this.showDrawer = true; } })
        Text('‹').fontSize(28).fontColor($r('app.color.text_primary'))
          .width(Size.ICON_HIT).height(Size.ICON_HIT).textAlign(TextAlign.Center)
          .onClick(() => { router.back(); })
        Text(T('sync_device_sync')).fontSize(FontSize.HEADER).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary')).layoutWeight(1)
      }
      .width('100%').height(Size.HEADER).padding({ left: Space.XS, right: Space.S })

      Scroll() {
        Column() {
          Text(T('dsync_how')).fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary'))
            .width('100%').padding(Space.M).margin({ bottom: Space.M })
            .backgroundColor($r('app.color.accent_surface')).borderRadius(Radius.GROUP)
          if (this.prefilled) {
            Text(T('dsync_prefilled')).fontSize(FontSize.SECTION).fontColor($r('app.color.accent'))
              .width('100%').padding(Space.M).margin({ bottom: Space.M })
              .backgroundColor($r('app.color.accent_surface')).borderRadius(Radius.GROUP)
          }
          Text(T('dsync_export_title')).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary')).width('100%')
          Text(T('dsync_export_hint'))
            .fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary'))
            .width('100%').margin({ top: Space.XS, bottom: Space.S })
          if (this.exportQr) {
            Column() {
              Image(this.exportQr).width(240).height(240).objectFit(ImageFit.Contain)
            }
            .width('100%').alignItems(HorizontalAlign.Center)
            .padding(Space.M).backgroundColor(Color.White).borderRadius(Radius.GROUP)
          } else if (this.qrFailed) {
            Text(T('dsync_qr_failed')).fontSize(FontSize.SECTION)
              .fontColor($r('app.color.danger')).width('100%').margin({ bottom: Space.S })
          }
          Text(this.exportText).fontSize(FontSize.SECTION).fontColor($r('app.color.text_primary'))
            .width('100%').padding(Space.M).margin({ top: Space.S })
            .backgroundColor($r('app.color.surface_raised')).borderRadius(Radius.GROUP)
          Text(T('dsync_copy_export')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
            .padding(Space.M)
            .onClick(() => { copyText(this.exportText, T('dsync_export_copied')); })

          Text(T('dsync_import_title')).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary')).width('100%').margin({ top: Space.L })
          Text(T('dsync_scan_import'))
            .fontSize(FontSize.COMPACT).fontColor($r('app.color.text_on_accent'))
            .padding({ left: Space.XL, right: Space.XL, top: Space.M, bottom: Space.M })
            .backgroundColor($r('app.color.accent')).borderRadius(Radius.CHIP)
            .margin({ top: Space.S })
            .onClick(() => { void this.startScan(); })
          TextArea({ placeholder: T('dsync_import_placeholder'), text: this.importText })
            .height(110).backgroundColor($r('app.color.field')).borderRadius(Radius.CONTROL)
            .margin({ top: Space.S })
            .onChange((v: string) => { this.importText = v; })
          Row() {
            Text(T('dsync_import_clipboard')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
              .padding(Space.M)
              .onClick(() => { void this.importFromClipboard(); })
            Text(T('dsync_apply_text')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
              .padding(Space.M)
              .onClick(() => { void this.handleImportText(this.importText); })
          }
          .width('100%')

          Text(T('dsync_ticket_title')).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary')).width('100%').margin({ top: Space.L })
          Text(T('dsync_ticket_hint'))
            .fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary'))
            .width('100%').margin({ top: Space.XS, bottom: Space.S })
          Text(this.busy ? T('dsync_ticket_claiming') : T('dsync_ticket_claim'))
            .fontSize(FontSize.COMPACT).fontColor($r('app.color.text_on_accent'))
            .padding({ left: Space.XL, right: Space.XL, top: Space.M, bottom: Space.M })
            .backgroundColor($r('app.color.accent')).borderRadius(Radius.CHIP)
            .onClick(() => { void this.claimTicket(); })
          if (this.ticketText) {
            if (this.ticketQr) {
              Column() {
                Image(this.ticketQr).width(200).height(200).objectFit(ImageFit.Contain)
              }
              .width('100%').alignItems(HorizontalAlign.Center)
              .padding(Space.M).margin({ top: Space.S })
              .backgroundColor(Color.White).borderRadius(Radius.GROUP)
            }
            Text(this.ticketText).fontSize(FontSize.SECTION).fontColor($r('app.color.text_primary'))
              .width('100%').padding(Space.M).margin({ top: Space.S })
              .backgroundColor($r('app.color.surface_raised')).borderRadius(Radius.GROUP)
            Text(T('dsync_ticket_copy')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
              .padding(Space.M)
              .onClick(() => { copyText(this.ticketText, T('dsync_ticket_copied')); })
          }
        }
        .width('100%').padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.XL })
        .alignItems(HorizontalAlign.Start)
      }
      .layoutWeight(1).width('100%')
    }
    .width('100%').height('100%').backgroundColor($r('app.color.bg_subtle'))
      NavDrawerOverlay({ current: 'pages/DeviceSyncPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
