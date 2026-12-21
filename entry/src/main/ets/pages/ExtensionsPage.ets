/**
 * 扩展页宿主（1.0.6 同步安卓版 ExtensionsScreen，此前鸿蒙缺失）。
 * 清单 GET /extension/catalog；打开时按 catalog.files 逐文件拉取
 * （/extension/catalog/file，content 为 base64，sha256 核对）落缓存目录，
 * ArkWeb 以 file:// 打开 index.html；注入 __DSH_EXTENSION__ 与主题变量。
 * bridge 与安卓同协议：页面发 window.ReactNativeWebView.postMessage(JSON)，
 * kind=ready/error/card/close/toast/fetch/action；fetch 经宿主
 * /extension/data 代取（只到登记过的服务），action 仅 chat.draft（复制草稿，
 * 鸿蒙无安卓分享预填通道），其余明确回绝。不注入任何凭据。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import fs from '@ohos.file.fs';
import { webview } from '@kit.ArkWeb';
import { API_PREFIX, ApiClient } from '../common/ApiClient';
import { ApiError, DeviceIdentity, HostSession } from '../common/Models';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { b64Decode, utf8Decode } from '../common/Bytes';
import { sha256Hex } from '../common/E2ee';
import { copyText } from '../common/Util';

interface ExtFile {
  path: string;
  sha256: string;
}

interface ExtRow {
  slug: string;
  name: string;
  desc: string;
  version: string;
  files: ExtFile[];
}

/** ArkWeb javaScriptProxy 注入对象：与安卓 ReactNativeWebView.postMessage 同名同形。 */
class ExtensionBridge {
  private handler: (raw: string) => void;

  constructor(handler: (raw: string) => void) {
    this.handler = handler;
  }

  postMessage(raw: string): void {
    this.handler(raw);
  }
}

function strOf(o: Record<string, Object>, k: string): string {
  const v: Object | undefined = o[k];
  return typeof v === 'string' ? v : '';
}

@Entry
@Component
struct ExtensionsPage {
  @State rows: ExtRow[] = [];
  @State loading: boolean = true;
  @State errorText: string = '';
  @State openTitle: string = '';
  @State openUri: string = '';
  @State busySlug: string = '';
  private client: ApiClient | null = null;
  private webController: webview.WebviewController = new webview.WebviewController();
  @State bridge: ExtensionBridge = new ExtensionBridge((raw: string) => {
    void this.handleBridge(raw);
  });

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
    const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, 'HarmonyOS 手机');
    this.client = new ApiClient(ctx, session, identity, (s: HostSession) => {
      void saveHostSession(ctx, s);
    });
    await this.load();
  }

  async load(): Promise<void> {
    if (!this.client) {
      return;
    }
    this.loading = true;
    try {
      const r: Record<string, Object> = await this.client.request<Record<string, Object>>(
        'GET', API_PREFIX + '/extension/catalog');
      const pkgs: Object | undefined = r['packages'];
      this.rows = [];
      if (Array.isArray(pkgs)) {
        for (const it of pkgs as Object[]) {
          const o: Record<string, Object> = it as Record<string, Object>;
          const slug: string = strOf(o, 'slug');
          if (!slug) {
            continue;
          }
          const files: ExtFile[] = [];
          const rawFiles: Object | undefined = o['files'];
          if (Array.isArray(rawFiles)) {
            for (const f of rawFiles as Object[]) {
              const fo: Record<string, Object> = f as Record<string, Object>;
              const fp: string = strOf(fo, 'path');
              if (fp) {
                files.push({ path: fp, sha256: strOf(fo, 'sha256') });
              }
            }
          }
          this.rows.push({
            slug: slug,
            name: strOf(o, 'name') || slug,
            desc: strOf(o, 'description') || strOf(o, 'purpose'),
            version: strOf(o, 'versionName') || strOf(o, 'version'),
            files: files
          });
        }
      }
      this.errorText = '';
    } catch (e) {
      this.errorText = e instanceof ApiError ? e.userText() : ('读取失败：' + (e as Error).message);
    } finally {
      this.loading = false;
    }
  }

  private safeRelPath(path: string): boolean {
    if (!path || path.startsWith('/') || path.indexOf('\\') >= 0) {
      return false;
    }
    const parts: string[] = path.split('/');
    for (const part of parts) {
      if (!part || part === '.' || part === '..') {
        return false;
      }
    }
    return true;
  }

  private writeBytes(path: string, bytes: Uint8Array): void {
    const slash: number = path.lastIndexOf('/');
    if (slash > 0) {
      try {
        fs.mkdirSync(path.substring(0, slash), true);
      } catch (e) {
        // 已存在忽略
      }
    }
    const file: fs.File = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(file.fd, bytes.buffer as ArrayBuffer);
    } finally {
      fs.closeSync(file);
    }
  }

  private writeText(path: string, text: string): void {
    const slash: number = path.lastIndexOf('/');
    if (slash > 0) {
      try {
        fs.mkdirSync(path.substring(0, slash), true);
      } catch (e) {
        // 已存在忽略
      }
    }
    const file: fs.File = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(file.fd, text);
    } finally {
      fs.closeSync(file);
    }
  }

  private replyBridge(id: string, ok: boolean, payload: Record<string, Object>): void {
    const reply: Record<string, Object> = { 'id': id, 'ok': ok, 'payload': payload };
    const js: string = "window.dispatchEvent(new CustomEvent('dsh-extension-reply',{detail:" +
      JSON.stringify(reply) + '}))';
    try {
      this.webController.runJavaScript(js);
    } catch (e) {
      // 页面已关闭时回包无处可去，静默
    }
  }

  async handleBridge(raw: string): Promise<void> {
    let msg: Record<string, Object>;
    try {
      msg = JSON.parse(raw) as Record<string, Object>;
    } catch (e) {
      return;
    }
    const kind: string = strOf(msg, 'kind');
    if (kind === 'ready') {
      return;
    }
    if (kind === 'error') {
      promptAction.showToast({ message: strOf(msg, 'message') || '扩展页报错' });
      return;
    }
    if (kind === 'card') {
      promptAction.showToast({ message: strOf(msg, 'title') || '扩展卡片' });
      return;
    }
    if (kind === 'toast') {
      promptAction.showToast({ message: strOf(msg, 'message') || strOf(msg, 'text') });
      return;
    }
    if (kind === 'close') {
      this.openTitle = '';
      this.openUri = '';
      return;
    }
    if (kind === 'fetch') {
      const id: string = strOf(msg, 'id');
      try {
        if (!this.client) {
          throw new Error('未连接宿主');
        }
        const body: Record<string, Object> = {
          'service': strOf(msg, 'service'),
          'path': strOf(msg, 'path'),
          'method': strOf(msg, 'method') || 'GET'
        };
        const rawBody: Object | undefined = msg['body'];
        if (typeof rawBody === 'string') {
          body['body'] = rawBody;
        }
        const ct: string = strOf(msg, 'contentType');
        if (ct) {
          body['contentType'] = ct;
        }
        const res: Record<string, Object> = await this.client.request<Record<string, Object>>(
          'POST', API_PREFIX + '/extension/data', { body: body });
        this.replyBridge(id, true, res);
      } catch (e) {
        this.replyBridge(id, false, {
          'error': e instanceof ApiError ? e.userText() : '扩展数据代取失败'
        });
      }
      return;
    }
    if (kind === 'action') {
      const id: string = strOf(msg, 'id');
      if (strOf(msg, 'action') === 'chat.draft') {
        const params: Object | undefined = msg['params'];
        let text: string = '';
        if (params && typeof params === 'object') {
          text = strOf(params as Record<string, Object>, 'text');
        }
        copyText(text.substring(0, 8000), '草稿已复制，粘贴到会话输入框');
        const openedResult: Record<string, Object> = { 'opened': 'clipboard' };
        this.replyBridge(id, true, { 'result': openedResult });
      } else {
        this.replyBridge(id, false, {
          'code': 'extension-action-unknown',
          'error': '这个动作 App 未开放'
        });
      }
    }
  }

  async openExt(row: ExtRow): Promise<void> {
    if (!this.client || this.busySlug) {
      return;
    }
    this.busySlug = row.slug;
    try {
      const dir: string = this.ctx().cacheDir + '/extensions/' +
        row.slug.replace(/[^A-Za-z0-9._-]/g, '_');
      try {
        fs.mkdirSync(dir, true);
      } catch (e) {
        // 已存在忽略
      }
      const wanted: ExtFile[] = row.files.length > 0 ? row.files : [{ path: 'index.html', sha256: '' }];
      let hasIndex: boolean = false;
      for (const f of wanted) {
        if (!this.safeRelPath(f.path)) {
          throw new Error('扩展包含非法路径：' + f.path);
        }
        const r: Record<string, Object> = await this.client.request<Record<string, Object>>(
          'GET', API_PREFIX + '/extension/catalog/file',
          { publicQuery: [['slug', row.slug], ['path', f.path]] });
        const content: string = strOf(r, 'content');
        if (!content) {
          throw new Error('扩展文件为空：' + f.path);
        }
        const bytes: Uint8Array = b64Decode(content);
        const expectSha: string = f.sha256 || strOf(r, 'sha256');
        if (expectSha) {
          const actualSha: string = await sha256Hex(bytes);
          if (actualSha !== expectSha.toLowerCase()) {
            throw new Error('文件校验失败：' + f.path);
          }
        }
        if (f.path === 'index.html') {
          hasIndex = true;
          let html: string = utf8Decode(bytes);
          const shim: string = '<script>window.__DSH_EXTENSION__={protocolVersion:"1",slug:' +
            JSON.stringify(row.slug) + ',theme:{mode:"system"}};</script>';
          if (html.indexOf('</head>') >= 0) {
            html = html.replace('</head>', shim + '</head>');
          } else {
            html = shim + html;
          }
          this.writeText(dir + '/' + f.path, html);
        } else {
          this.writeBytes(dir + '/' + f.path, bytes);
        }
      }
      if (!hasIndex) {
        throw new Error('扩展包缺 index.html');
      }
      this.openTitle = row.name;
      this.openUri = 'file://' + dir + '/index.html';
    } catch (e) {
      promptAction.showToast({
        message: e instanceof ApiError ? e.userText() : ('扩展打开失败：' + (e as Error).message)
      });
    } finally {
      this.busySlug = '';
    }
  }

  build() {
    Column() {
      Row() {
        Text('‹').fontSize(28).fontColor($r('app.color.text_primary'))
          .width(Size.ICON_HIT).height(Size.ICON_HIT).textAlign(TextAlign.Center)
          .onClick(() => {
            if (this.openTitle) {
              this.openTitle = '';
              this.openUri = '';
            } else {
              router.back();
            }
          })
        Text(this.openTitle ? this.openTitle : '扩展页')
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

      if (this.openTitle) {
        Web({ src: this.openUri, controller: this.webController })
          .javaScriptAccess(true)
          .domStorageAccess(true)
          .javaScriptProxy({
            object: this.bridge,
            name: 'ReactNativeWebView',
            methodList: ['postMessage'],
            controller: this.webController
          })
          .layoutWeight(1).width('100%')
      } else if (this.loading && this.rows.length === 0) {
        LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
      } else if (this.rows.length === 0 && !this.errorText) {
        Text('这台电脑没有给手机声明扩展页。宿主插件升级后，扩展会出现在这里。')
          .fontSize(FontSize.ROW).fontColor($r('app.color.text_secondary')).textAlign(TextAlign.Center)
          .padding({ left: Space.XXL, right: Space.XXL }).margin({ top: 48 })
      } else {
        List() {
          ForEach(this.rows, (row: ExtRow) => {
            ListItem() {
              Column() {
                Row() {
                  Text(row.name).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.text_primary')).layoutWeight(1)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  if (row.version) {
                    Text(row.version).fontSize(FontSize.MICRO).fontColor($r('app.color.text_secondary'))
                      .backgroundColor($r('app.color.field')).borderRadius(Radius.BADGE)
                      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  }
                }
                .width('100%')
                if (row.desc) {
                  Text(row.desc).fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary'))
                    .width('100%').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                    .margin({ top: Space.XS })
                }
                Text(this.busySlug === row.slug ? '打开中…' : '打开扩展')
                  .fontSize(FontSize.SECTION).fontColor($r('app.color.accent'))
                  .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                  .backgroundColor($r('app.color.field')).borderRadius(Radius.CHIP)
                  .margin({ top: Space.S })
                  .onClick(() => { void this.openExt(row); })
              }
              .width('100%').alignItems(HorizontalAlign.Start).padding(Space.M)
              .backgroundColor($r('app.color.surface_raised')).borderRadius(Radius.GROUP)
              .margin({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
            }
            .onClick(() => { void this.openExt(row); })
          }, (row: ExtRow) => row.slug)
        }
        .layoutWeight(1).width('100%')
      }
    }
    .width('100%').height('100%').backgroundColor($r('app.color.bg_subtle'))
  }
}
