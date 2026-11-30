/**
 * 文件浏览页。
 *
 * 数据：GET /api/mobile/v1/directory/listing。不带 path 时宿主回主目录
 * （home-relative 语义，见契约 §4.6：宿主侧解析，不许把 ~ / . 这类相对写法
 * 原样甩给宿主）。path 是私密参数 —— 它暴露「在哪个目录干活」，按契约封进
 * X-Dsh-Params，不进 URL（ApiClient.listDirectory 已处理）。
 *
 * 点文件 → 只读预览页（/file/read）；当前目录可「在此新建会话」（/session/new 带 cwd）。
 * 目录历史：页内维护一个路径栈，系统返回先回上一级目录，回到起点再退出页面。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import {
  ApiError, DeviceIdentity, DirCrumb, DirEntry, DirListing, HostSession
} from '../common/Models';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { baseName, formatSize, formatTime } from '../common/Util';

interface FilesParams {
  path?: string;
}

@Entry
@Component
struct FilesPage {
  @State listing: DirListing | null = null;
  @State loading: boolean = true;
  @State errorText: string = '';
  @State showHidden: boolean = false;
  @State creating: boolean = false;
  private client: ApiClient | null = null;
  private history: string[] = [];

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
    const params = router.getParams() as FilesParams;
    await this.load(params && params.path ? params.path : undefined, false);
  }

  onBackPress(): boolean {
    if (this.history.length > 0) {
      const prev: string = this.history.pop() as string;
      void this.load(prev ? prev : undefined, false);
      return true;
    }
    return false;
  }

  async load(path: string | undefined, push: boolean): Promise<void> {
    if (!this.client) {
      return;
    }
    if (push && this.listing) {
      this.history.push(this.listing.path);
    }
    this.loading = true;
    try {
      this.listing = await this.client.listDirectory(path);
      this.errorText = '';
    } catch (e) {
      // 宿主对坏目录回明文 { error: { code, message } }，code 有
      // permission / not-found / not-directory 等，文案直接展示宿主给的 message。
      if (e instanceof ApiError && e.httpStatus === 401) {
        router.replaceUrl({ url: 'pages/PairPage' });
        return;
      }
      this.errorText = e instanceof ApiError ? e.userText() : ('读取目录失败：' + (e as Error).message);
    } finally {
      this.loading = false;
    }
  }

  private entries(): DirEntry[] {
    if (!this.listing) {
      return [];
    }
    if (this.showHidden) {
      return this.listing.entries;
    }
    return this.listing.entries.filter((e: DirEntry) => !e.hidden);
  }

  private crumbs(): DirCrumb[] {
    return this.listing ? this.listing.crumbs : [];
  }

  async newSessionHere(): Promise<void> {
    if (!this.client || !this.listing || this.creating) {
      return;
    }
    this.creating = true;
    try {
      const id: string = await this.client.newSession(this.listing.path);
      router.pushUrl({
        url: 'pages/ChatPage',
        params: { 'sessionId': id, 'title': baseName(this.listing.path) }
      });
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : '新建会话失败' });
    } finally {
      this.creating = false;
    }
  }

  build() {
    Column() {
      Row() {
        Text('‹')
          .fontSize(28)
          .fontColor($r('app.color.text_primary'))
          .width(Size.ICON_HIT)
          .height(Size.ICON_HIT)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            router.back();
          })
        Text('文件')
          .fontSize(FontSize.HEADER)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        Text(this.showHidden ? '隐藏 .文件' : '显示 .文件')
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            this.showHidden = !this.showHidden;
          })
        Text(this.creating ? '创建中…' : '在此新建会话')
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .enabled(!this.creating && this.listing !== null)
          .onClick(() => {
            void this.newSessionHere();
          })
      }
      .width('100%')
      .height(Size.HEADER)
      .padding({ left: Space.XS, right: Space.S })

      if (this.listing) {
        // 面包屑：点任意一级跳回该级目录
        Scroll() {
          Row() {
            ForEach(this.crumbs(), (c: DirCrumb, idx: number) => {
              Row() {
                if (idx > 0) {
                  Text(' / ')
                    .fontSize(FontSize.COMPACT)
                    .fontColor($r('app.color.text_tertiary'))
                }
                Text(c.name)
                  .fontSize(FontSize.COMPACT)
                  .fontColor($r('app.color.accent'))
                  .onClick(() => {
                    void this.load(c.path, true);
                  })
              }
            }, (c: DirCrumb) => c.path)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }

      if (this.errorText) {
        Text(this.errorText)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.danger'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }

      if (this.loading && !this.listing) {
        LoadingProgress()
          .width(28)
          .height(28)
          .color($r('app.color.text_tertiary'))
          .margin({ top: 40 })
      } else if (this.listing) {
        if (this.listing.truncated) {
          Text('目录内容过多，只显示了前一部分')
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.warning'))
            .width('100%')
            .padding({ left: Space.PAGE, bottom: Space.XS })
        }
        List() {
          ForEach(this.entries(), (e: DirEntry) => {
            ListItem() {
              Row() {
                Text(e.kind === 'folder' ? '📁' : '📄')
                  .fontSize(FontSize.TITLE)
                  .width(28)
                Column() {
                  Text(e.name)
                    .fontSize(FontSize.ROW)
                    .fontColor(e.hidden ? $r('app.color.text_tertiary') : $r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  if (e.kind === 'file') {
                    Text(`${formatSize(e.size)}  ${formatTime(e.modified)}`)
                      .fontSize(FontSize.CAPTION)
                      .fontColor($r('app.color.text_tertiary'))
                      .margin({ top: 2 })
                  }
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Text('›')
                  .fontSize(FontSize.ROW)
                  .fontColor($r('app.color.text_tertiary'))
              }
              .width('100%')
              .constraintSize({ minHeight: Size.ROW_STD })
              .padding({ left: Space.PAGE, right: Space.PAGE })
            }
            .onClick(() => {
              if (e.kind === 'folder') {
                void this.load(e.path, true);
              } else {
                router.pushUrl({ url: 'pages/FilePreviewPage', params: { 'path': e.path } });
              }
            })
          }, (e: DirEntry) => e.path)
        }
        .layoutWeight(1)
        .width('100%')
        .divider({ strokeWidth: 0.5, color: $r('app.color.divider'), startMargin: 56, endMargin: Space.PAGE })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg'))
  }
}
