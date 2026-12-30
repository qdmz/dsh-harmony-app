/**
 * 会话产物（1.0.6 同步安卓版 ArtifactScreen/SessionArtifacts，此前鸿蒙点了没反应）。
 * 列表：宿主 presentedFiles 优先 + 消息文本本地识别，POST /session/artifacts 查存在/大小。
 * 预览：html 落缓存文件用 ArkWeb 打开；mp4 等落缓存用 Video 播放（http 视频/音频
 * 直接网络播放）；图片/文本走 FilePreviewPage；其它文件可「保存到文件」走系统文档
 * picker（DocumentViewPicker.save，官方保存用户文件指南），失败回落缓存+复制路径。
 * 入口：ChatPage「⋯」→ 会话产物；路由参数 sessionId。
 * 1.1.0：抽屉 / 概览快捷入口不带 sessionId 时是全局「产物文件」页（对齐安卓 ArtifactsHomeScreen）：
 * 1.1.1 合规：每行产物标「AI 生成」；「保存到文件」对能写注释/声明行的文本文件在开头加 AI 生成声明行
 * （common/AiLabel stampTextFile），JSON/CSV/图片等写不进的在保存前弹提示，用户确认后才保存原文件。
 * 聚合最近 12 个会话（各取最近 60 条消息）交付的产物，按路径去重，每行记住来源会话；不再显示「缺少会话 ID」。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import fs from '@ohos.file.fs';
import { webview } from '@kit.ArkWeb';
import { picker } from '@kit.CoreFileKit';
import { API_PREFIX, ApiClient } from '../common/ApiClient';
import {
  ApiError, ChatMessage, DeviceIdentity, FileBytes, HostSession, MessagesResult, SessionSummary
} from '../common/Models';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { ArtifactRef, artifactKind, artifactName, detectArtifacts } from '../common/ArtifactDetect';
import { addFavorite } from '../common/Favorites';
import { copyText } from '../common/Util';
import { aiHeaderLine, stampTextFile } from '../common/AiLabel';
import { utf8Decode, utf8Encode } from '../common/Bytes';
import { AiTag } from '../components/Ui';
import { isEnglish, T, TF } from '../common/I18n';
import { NavDrawerOverlay, NavMenuButton } from '../components/NavDrawer';

/** 本机设备显示名（与 PairPage 同口径，配对时报给宿主，不是界面文案）。 */
const DEVICE_DISPLAY_NAME: string = T('device_name_harmonyos_phone');

interface ArtifactsParams {
  sessionId?: string;
}

interface ArtifactRow {
  path: string;
  name: string;
  kind: string;
  sizeText: string;
  missing: boolean;
  /** 来源会话（读文件 / 收藏时用）。 */
  sid: string;
  /** 来源会话标题（全局页显示）。 */
  from: string;
}

/** 全局页聚合的会话数 / 每会话消息数（对齐安卓）。 */
const GLOBAL_SESSIONS: number = 12;
const GLOBAL_MESSAGES: number = 60;

function sizeTextOf(bytes: number): string {
  if (bytes <= 0) {
    return '';
  }
  if (bytes < 1024) {
    return bytes + ' B';
  }
  if (bytes < 1024 * 1024) {
    return (bytes / 1024).toFixed(1) + ' KB';
  }
  return (bytes / 1024 / 1024).toFixed(1) + ' MB';
}

@Entry
@Component
struct ArtifactsPage {
  @State showDrawer: boolean = false;
  @State rows: ArtifactRow[] = [];
  @State loading: boolean = true;
  @State errorText: string = '';
  @State previewTitle: string = '';
  @State previewKind: string = '';
  @State previewUri: string = '';
  @State busyPath: string = '';
  private sessionId: string = '';
  private client: ApiClient | null = null;
  private webController: webview.WebviewController = new webview.WebviewController();

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const params: ArtifactsParams = router.getParams() as ArtifactsParams;
    this.sessionId = params && params.sessionId ? params.sessionId : '';
    const ctx = this.ctx();
    const session: HostSession | null = await loadHostSession(ctx);
    if (!session) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, DEVICE_DISPLAY_NAME);
    this.client = new ApiClient(ctx, session, identity, (s: HostSession) => {
      void saveHostSession(ctx, s);
    });
    await this.load();
  }

  /** 全局「产物文件」：最近会话里交付的产物。 */
  async loadGlobal(): Promise<void> {
    if (!this.client) {
      return;
    }
    const client: ApiClient = this.client;
    this.loading = true;
    try {
      const all: SessionSummary[] = (await client.getSessions()).items;
      const withId: SessionSummary[] = all.filter((x: SessionSummary) => !!x.sessionId);
      withId.sort((a: SessionSummary, b: SessionSummary) => (b.updatedAt || 0) - (a.updatedAt || 0));
      const list: SessionSummary[] = withId.slice(0, GLOBAL_SESSIONS);
      const out: ArtifactRow[] = [];
      const seen: Record<string, boolean> = {};
      for (const sess of list) {
        let msgs: MessagesResult;
        try {
          msgs = await client.getMessages(sess.sessionId, { limit: GLOBAL_MESSAGES });
        } catch (e) {
          continue;
        }
        const push = (p: string): void => {
          if (p && !seen[p]) {
            seen[p] = true;
            out.push({
              path: p, name: artifactName(p), kind: artifactKind(p), sizeText: '', missing: false,
              sid: sess.sessionId, from: sess.title ? sess.title : sess.sessionId
            });
          }
        };
        for (const m of msgs.items as ChatMessage[]) {
          if (m.presentedFiles) {
            for (const f of m.presentedFiles) {
              push(f.path);
            }
          }
          if (m.text) {
            for (const r of detectArtifacts(m.text)) {
              push(r.path);
            }
          }
        }
        this.rows = out.slice();
      }
      this.rows = out;
      this.errorText = '';
    } catch (e) {
      this.errorText = e instanceof ApiError ? e.userText() : TF('art_load_failed', (e as Error).message);
    } finally {
      this.loading = false;
    }
  }

  async load(): Promise<void> {
    if (!this.client) {
      this.loading = false;
      return;
    }
    if (!this.sessionId) {
      await this.loadGlobal();
      return;
    }
    this.loading = true;
    try {
      const msgs: MessagesResult = await this.client.getMessages(this.sessionId, { limit: 200 });
      const refs: ArtifactRef[] = [];
      const seen: Record<string, boolean> = {};
      const pushRef = (p: string): void => {
        if (p && !seen[p]) {
          seen[p] = true;
          refs.push({ path: p, name: artifactName(p), kind: artifactKind(p) });
        }
      };
      for (const m of msgs.items as ChatMessage[]) {
        if (m.presentedFiles) {
          for (const f of m.presentedFiles) {
            pushRef(f.path);
          }
        }
        if (m.text) {
          for (const r of detectArtifacts(m.text)) {
            pushRef(r.path);
          }
        }
      }
      const meta: Record<string, Record<string, Object>> = {};
      const localPaths: string[] = refs.filter((r: ArtifactRef) => !r.path.startsWith('http'))
        .map((r: ArtifactRef) => r.path);
      if (localPaths.length > 0) {
        try {
          const resp: Record<string, Object> = await this.client.request<Record<string, Object>>(
            'POST', API_PREFIX + '/session/artifacts', { body: { 'sessionId': this.sessionId, 'paths': localPaths } });
          const items: Object | undefined = resp['items'];
          if (Array.isArray(items)) {
            for (const it of items as Object[]) {
              const o: Record<string, Object> = it as Record<string, Object>;
              const p: Object | undefined = o['path'];
              if (typeof p === 'string') {
                meta[p] = o;
              }
            }
          }
        } catch (e) {
          // 老宿主无此端点时只展示识别结果，不报错
        }
      }
      this.rows = refs.map((r: ArtifactRef): ArtifactRow => {
        const o: Record<string, Object> | undefined = meta[r.path];
        let sizeText: string = '';
        let missing: boolean = false;
        if (o) {
          const sz: Object | undefined = o['size'];
          if (typeof sz === 'number') {
            sizeText = sizeTextOf(sz);
          }
          const status: Object | undefined = o['status'];
          missing = o['exists'] === false || o['missing'] === true ||
            (typeof status === 'string' && status !== 'ok');
        }
        return {
          path: r.path, name: r.name, kind: r.kind, sizeText: sizeText, missing: missing, sid: this.sessionId, from: ''
        };
      });
      this.errorText = '';
    } catch (e) {
      this.errorText = e instanceof ApiError ? e.userText() : TF('art_load_failed', (e as Error).message);
    } finally {
      this.loading = false;
    }
  }

  private async writeBytes(path: string, mode: number, bytes: Uint8Array): Promise<void> {
    const file: fs.File = await fs.open(path, mode);
    try {
      await fs.write(file.fd, bytes.buffer as ArrayBuffer);
    } finally {
      await fs.close(file);
    }
  }

  private async writeCache(name: string, bytes: Uint8Array): Promise<string> {
    const dir: string = this.ctx().cacheDir + '/artifacts';
    try {
      if (!(await fs.access(dir))) {
        await fs.mkdir(dir, true);
      }
    } catch (e) {
      // 目录已存在等情况忽略
    }
    const safe: string = name.replace(/[^A-Za-z0-9._-]/g, '_');
    const path: string = dir + '/' + safe;
    await this.writeBytes(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC, bytes);
    return path;
  }

  async openRow(row: ArtifactRow): Promise<void> {
    if (row.path.startsWith('http')) {
      if (row.kind === 'video' || row.kind === 'audio') {
        // 网络视频/音频直接用 Video 组件播，不绕浏览器页。
        this.previewTitle = row.name;
        this.previewKind = row.kind;
        this.previewUri = row.path;
        return;
      }
      router.pushUrl({ url: 'pages/HostWebPage', params: { 'mode': 'browser', 'url': row.path } });
      return;
    }
    if (row.kind === 'image' || row.kind === 'text') {
      router.pushUrl({
        url: 'pages/FilePreviewPage',
        params: { 'path': row.path, 'sessionId': row.sid }
      });
      return;
    }
    if (!this.client || this.busyPath) {
      return;
    }
    this.busyPath = row.path;
    try {
      const fb: FileBytes = await this.client.readFile(row.path, row.sid, 128 * 1024 * 1024);
      const local: string = await this.writeCache(row.name, fb.bytes);
      this.previewTitle = row.name;
      this.previewKind = row.kind;
      this.previewUri = 'file://' + local;
      if (row.kind !== 'html' && row.kind !== 'video' && row.kind !== 'audio') {
        copyText(local, '');
        promptAction.showToast({ message: TF('art_cached_path_copied', local) });
        this.previewTitle = '';
        this.previewUri = '';
      }
    } catch (e) {
      promptAction.showToast({
        message: e instanceof ApiError ? e.userText() : T('art_fetch_failed')
      });
    } finally {
      this.busyPath = '';
    }
  }

  /**
   * 保存到文件：拉字节后走系统文档 picker 让用户选位置（DocumentViewPicker.save，
   * 无需存储权限，返回的 uri 有读写授权），再把字节写进去。用户取消静默返回；
   * picker/写入失败回落到 App 缓存 + 复制路径，不让文件丢在半路。
   */
  /**
   * 保存前的 AI 标识处理：能写声明行的文本返回加好声明的字节；写不进的（二进制、JSON/CSV 等）弹提示，
   * 用户点「仍然保存」返回原字节，取消返回 null。
   */
  private async aiStampForSave(name: string, bytes: Uint8Array): Promise<Uint8Array | null> {
    const en: boolean = isEnglish();
    if (aiHeaderLine(name, en) !== null) {
      let text: string | null = null;
      try {
        text = utf8Decode(bytes);
      } catch (e) {
        text = null;
      }
      if (text !== null) {
        const stamped: string | null = stampTextFile(name, text, en);
        if (stamped !== null) {
          return utf8Encode(stamped);
        }
      }
    }
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: T('art_ai_notice_title'),
        message: TF('art_ai_notice_msg', name),
        buttons: [
          { text: T('cancel'), color: '#7A7D83' },
          { text: T('art_ai_notice_ok'), color: '#4F5BD5' }
        ]
      });
      return res.index === 1 ? bytes : null;
    } catch (e) {
      return null;
    }
  }

  async saveRow(row: ArtifactRow): Promise<void> {
    if (!this.client || this.busyPath || row.path.startsWith('http')) {
      return;
    }
    this.busyPath = row.path;
    let bytes: Uint8Array | null = null;
    try {
      const fb: FileBytes = await this.client.readFile(row.path, row.sid, 128 * 1024 * 1024);
      const marked: Uint8Array | null = await this.aiStampForSave(row.name, fb.bytes);
      if (marked === null) {
        promptAction.showToast({ message: T('cancelled') });
        return;
      }
      bytes = marked;
      const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      options.newFileNames = [row.name];
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(this.ctx());
      const uris: string[] = await documentPicker.save(options);
      if (!uris || uris.length === 0) {
        promptAction.showToast({ message: T('cancelled') });
        return;
      }
      await this.writeBytes(uris[0], fs.OpenMode.READ_WRITE, bytes);
      promptAction.showToast({ message: TF('art_saved_to_file', row.name) });
    } catch (e) {
      if (bytes !== null) {
        const local: string = await this.writeCache(row.name, bytes);
        copyText(local, '');
        promptAction.showToast({ message: TF('art_save_fallback', local) });
      } else {
        promptAction.showToast({
          message: e instanceof ApiError ? e.userText() : TF('art_save_failed', (e as Error).message)
        });
      }
    } finally {
      this.busyPath = '';
    }
  }

  async favorite(row: ArtifactRow): Promise<void> {
    await addFavorite(this.ctx(), {
      id: 'fav-' + Date.now().toString(),
      title: row.name,
      body: row.path,
      tags: T('art_tag'),
      note: '',
      sessionId: row.sid,
      path: row.path,
      createdAt: Date.now()
    });
    promptAction.showToast({ message: T('art_favorited') });
  }

  build() {
    Stack() {
    Column() {
      Row() {
        NavMenuButton({ onTap: () => { this.showDrawer = true; } })
        Text('‹').fontSize(28).fontColor($r('app.color.text_primary'))
          .width(Size.ICON_HIT).height(Size.ICON_HIT).textAlign(TextAlign.Center)
          .onClick(() => {
            if (this.previewTitle) {
              this.previewTitle = '';
              this.previewUri = '';
            } else {
              router.back();
            }
          })
        Text(this.previewTitle ? this.previewTitle : (this.sessionId ? T('art_title') : T('nav_artifacts')))
          .fontSize(FontSize.HEADER).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary')).layoutWeight(1)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(T('refresh')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent')).padding(Space.S)
          .onClick(() => { void this.load(); })
      }
      .width('100%').height(Size.HEADER).padding({ left: Space.XS, right: Space.S })

      if (this.errorText) {
        Text(this.errorText).fontSize(FontSize.COMPACT).fontColor($r('app.color.danger'))
          .width('100%').padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }

      if (this.previewTitle && this.previewKind === 'html') {
        Web({ src: this.previewUri, controller: this.webController })
          .javaScriptAccess(true)
          .domStorageAccess(true)
          .layoutWeight(1).width('100%')
      } else if (this.previewTitle && (this.previewKind === 'video' || this.previewKind === 'audio')) {
        Column() {
          Video({ src: this.previewUri, previewUri: '' })
            .width('100%').height(320)
            .controls(true)
            .autoPlay(true)
          Text(T('art_video_hint'))
            .fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary'))
            .padding(Space.M)
        }
        .layoutWeight(1).width('100%')
      } else if (this.loading && this.rows.length === 0) {
        LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
      } else if (this.rows.length === 0 && !this.errorText) {
        Text(this.sessionId ? T('art_empty') : T('art_empty_global'))
          .fontSize(FontSize.ROW).fontColor($r('app.color.text_secondary')).textAlign(TextAlign.Center)
          .padding({ left: Space.XXL, right: Space.XXL }).margin({ top: 48 })
      } else {
        List() {
          ForEach(this.rows, (row: ArtifactRow) => {
            ListItem() {
              Column() {
                Row() {
                  Text(row.name).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.text_primary')).layoutWeight(1)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  AiTag().margin({ left: Space.XS, right: Space.XS })
                  Text(row.missing ? T('art_missing') : (row.sizeText ? row.sizeText : row.kind))
                    .fontSize(FontSize.MICRO)
                    .fontColor(row.missing ? $r('app.color.danger') : $r('app.color.text_secondary'))
                    .backgroundColor($r('app.color.field')).borderRadius(Radius.BADGE)
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                }
                .width('100%')
                Text(row.from ? row.from + ' · ' + row.path : row.path)
                  .fontSize(FontSize.SECTION).fontColor($r('app.color.text_tertiary'))
                  .width('100%').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .margin({ top: Space.XS })
                Flex({ wrap: FlexWrap.Wrap }) {
                  Text(this.busyPath === row.path ? T('art_fetching') : T('open'))
                    .fontSize(FontSize.SECTION).fontColor($r('app.color.accent'))
                    .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                    .backgroundColor($r('app.color.field')).borderRadius(Radius.CHIP)
                    .margin({ right: Space.S })
                    .onClick(() => { void this.openRow(row); })
                  if (!row.path.startsWith('http')) {
                    Text(T('art_save_to_file')).fontSize(FontSize.SECTION).fontColor($r('app.color.text_primary'))
                      .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                      .backgroundColor($r('app.color.field')).borderRadius(Radius.CHIP)
                      .margin({ right: Space.S })
                      .onClick(() => { void this.saveRow(row); })
                  }
                  Text(T('sync_favorites_short')).fontSize(FontSize.SECTION).fontColor($r('app.color.text_primary'))
                    .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                    .backgroundColor($r('app.color.field')).borderRadius(Radius.CHIP)
                    .margin({ right: Space.S })
                    .onClick(() => { void this.favorite(row); })
                  Text(T('art_copy_path')).fontSize(FontSize.SECTION).fontColor($r('app.color.text_primary'))
                    .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                    .backgroundColor($r('app.color.field')).borderRadius(Radius.CHIP)
                    .onClick(() => { copyText(row.path, T('art_path_copied')); })
                }
                .margin({ top: Space.S })
              }
              .width('100%').alignItems(HorizontalAlign.Start).padding(Space.M)
              .backgroundColor($r('app.color.surface_raised')).borderRadius(Radius.GROUP)
              .margin({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
            }
            .onClick(() => { void this.openRow(row); })
          }, (row: ArtifactRow) => row.path)
        }
        .layoutWeight(1).width('100%')
      }
    }
    .width('100%').height('100%').backgroundColor($r('app.color.bg_subtle'))
      NavDrawerOverlay({ current: 'pages/ArtifactsPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
