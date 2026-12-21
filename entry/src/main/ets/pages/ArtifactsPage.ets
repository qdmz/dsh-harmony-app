/**
 * 会话产物（1.0.6 同步安卓版 ArtifactScreen/SessionArtifacts，此前鸿蒙点了没反应）。
 * 列表：宿主 presentedFiles 优先 + 消息文本本地识别，POST /session/artifacts 查存在/大小。
 * 预览：html 落缓存文件用 ArkWeb 打开；mp4 等落缓存用 Video 播放；图片/文本走 FilePreviewPage；
 * 其它文件拉到缓存并复制路径（鸿蒙无通用保存 picker 时的降级，见 SYNC-1.0.6.md）。
 * 入口：ChatPage「⋯」→ 会话产物；路由参数 sessionId。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import fs from '@ohos.file.fs';
import { webview } from '@kit.ArkWeb';
import { API_PREFIX, ApiClient } from '../common/ApiClient';
import {
  ApiError, ChatMessage, DeviceIdentity, FileBytes, HostSession, MessagesResult
} from '../common/Models';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { ArtifactRef, artifactKind, artifactName, detectArtifacts } from '../common/ArtifactDetect';
import { addFavorite } from '../common/Favorites';
import { copyText } from '../common/Util';

interface ArtifactsParams {
  sessionId?: string;
}

interface ArtifactRow {
  path: string;
  name: string;
  kind: string;
  sizeText: string;
  missing: boolean;
}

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
    const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, 'HarmonyOS 手机');
    this.client = new ApiClient(ctx, session, identity, (s: HostSession) => {
      void saveHostSession(ctx, s);
    });
    await this.load();
  }

  async load(): Promise<void> {
    if (!this.client || !this.sessionId) {
      this.loading = false;
      this.errorText = '缺少会话 ID';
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
        return { path: r.path, name: r.name, kind: r.kind, sizeText: sizeText, missing: missing };
      });
      this.errorText = '';
    } catch (e) {
      this.errorText = e instanceof ApiError ? e.userText() : ('读取失败：' + (e as Error).message);
    } finally {
      this.loading = false;
    }
  }

  private writeCache(name: string, bytes: Uint8Array): string {
    const dir: string = this.ctx().cacheDir + '/artifacts';
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      // 目录已存在等情况忽略
    }
    const safe: string = name.replace(/[^A-Za-z0-9._-]/g, '_');
    const path: string = dir + '/' + safe;
    const file: fs.File = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(file.fd, bytes.buffer as ArrayBuffer);
    } finally {
      fs.closeSync(file);
    }
    return path;
  }

  async openRow(row: ArtifactRow): Promise<void> {
    if (row.path.startsWith('http')) {
      router.pushUrl({ url: 'pages/HostWebPage', params: { 'mode': 'browser', 'url': row.path } });
      return;
    }
    if (row.kind === 'image' || row.kind === 'text') {
      router.pushUrl({
        url: 'pages/FilePreviewPage',
        params: { 'path': row.path, 'sessionId': this.sessionId }
      });
      return;
    }
    if (!this.client || this.busyPath) {
      return;
    }
    this.busyPath = row.path;
    try {
      const fb: FileBytes = await this.client.readFile(row.path, this.sessionId, 128 * 1024 * 1024);
      const local: string = this.writeCache(row.name, fb.bytes);
      this.previewTitle = row.name;
      this.previewKind = row.kind;
      this.previewUri = 'file://' + local;
      if (row.kind !== 'html' && row.kind !== 'video' && row.kind !== 'audio') {
        copyText(local, '');
        promptAction.showToast({ message: '已下载到 App 缓存，路径已复制：' + local });
        this.previewTitle = '';
        this.previewUri = '';
      }
    } catch (e) {
      promptAction.showToast({
        message: e instanceof ApiError ? e.userText() : '产物拉取失败，请确认文件还在电脑上'
      });
    } finally {
      this.busyPath = '';
    }
  }

  async favorite(row: ArtifactRow): Promise<void> {
    await addFavorite(this.ctx(), {
      id: 'fav-' + Date.now().toString(),
      title: row.name,
      body: row.path,
      tags: '产物',
      note: '',
      sessionId: this.sessionId,
      path: row.path,
      createdAt: Date.now()
    });
    promptAction.showToast({ message: '已收藏到离线库' });
  }

  build() {
    Column() {
      Row() {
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
        Text(this.previewTitle ? this.previewTitle : '会话产物')
          .fontSize(FontSize.HEADER).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary')).layoutWeight(1)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text('刷新').fontSize(FontSize.COMPACT).fontColor($r('app.color.accent')).padding(Space.S)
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
          Text('播放器打不开时，可在文件页找到原文件，或让助手转成 mp4 再发。')
            .fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary'))
            .padding(Space.M)
        }
        .layoutWeight(1).width('100%')
      } else if (this.loading && this.rows.length === 0) {
        LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
      } else if (this.rows.length === 0 && !this.errorText) {
        Text('这个会话还没有识别到产物文件。对话里交付的 mp4/html/图片/文档会出现在这里。')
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
                  Text(row.missing ? '已缺失' : (row.sizeText ? row.sizeText : row.kind))
                    .fontSize(FontSize.MICRO)
                    .fontColor(row.missing ? $r('app.color.danger') : $r('app.color.text_secondary'))
                    .backgroundColor($r('app.color.field')).borderRadius(Radius.BADGE)
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                }
                .width('100%')
                Text(row.path).fontSize(FontSize.SECTION).fontColor($r('app.color.text_tertiary'))
                  .width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .margin({ top: Space.XS })
                Row() {
                  Text(this.busyPath === row.path ? '拉取中…' : '打开')
                    .fontSize(FontSize.SECTION).fontColor($r('app.color.accent'))
                    .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                    .backgroundColor($r('app.color.field')).borderRadius(Radius.CHIP)
                    .margin({ right: Space.S })
                    .onClick(() => { void this.openRow(row); })
                  Text('收藏').fontSize(FontSize.SECTION).fontColor($r('app.color.text_primary'))
                    .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                    .backgroundColor($r('app.color.field')).borderRadius(Radius.CHIP)
                    .margin({ right: Space.S })
                    .onClick(() => { void this.favorite(row); })
                  Text('复制路径').fontSize(FontSize.SECTION).fontColor($r('app.color.text_primary'))
                    .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                    .backgroundColor($r('app.color.field')).borderRadius(Radius.CHIP)
                    .onClick(() => { copyText(row.path, '路径已复制'); })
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
  }
}
