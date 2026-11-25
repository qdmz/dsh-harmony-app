/**
 * 文件浏览页。
 *
 * 数据：GET /api/mobile/v1/directory/listing。不带 path 时宿主回主目录
 * （home-relative 语义，见契约 §4.6：宿主侧解析，不许把 ~ / . 这类相对写法
 * 原样甩给宿主）。path 是私密参数 —— 它暴露「在哪个目录干活」，按契约封进
 * X-Dsh-Params，不进 URL（ApiClient.listDirectory 已处理）。
 *
 * 第一期只浏览（面包屑 + 目录下钻 + 文件大小/时间展示）；下载走
 * /file/content 的信封解封、上传走 v3 分片，都是第二期（见 README）。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import { ApiClient } from '../common/ApiClient';
import {
  ApiError, DeviceIdentity, DirCrumb, DirEntry, DirListing, HostSession
} from '../common/Models';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';

function formatSize(bytes?: number): string {
  if (bytes === undefined) {
    return '';
  }
  if (bytes < 1024) {
    return `${bytes} B`;
  }
  if (bytes < 1024 * 1024) {
    return `${(bytes / 1024).toFixed(1)} KB`;
  }
  if (bytes < 1024 * 1024 * 1024) {
    return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
  }
  return `${(bytes / 1024 / 1024 / 1024).toFixed(2)} GB`;
}

function formatTime(ms?: number): string {
  if (!ms) {
    return '';
  }
  const d: Date = new Date(ms);
  const pad = (n: number): string => (n < 10 ? '0' + n : String(n));
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

@Entry
@Component
struct FilesPage {
  @State listing: DirListing | null = null;
  @State loading: boolean = true;
  @State errorText: string = '';
  private client: ApiClient | null = null;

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
    await this.load(undefined);
  }

  async load(path?: string): Promise<void> {
    if (!this.client) {
      return;
    }
    this.loading = true;
    try {
      this.listing = await this.client.listDirectory(path);
      this.errorText = '';
    } catch (e) {
      // 宿主对坏目录回明文 { error: { code, message } }，code 有
      // permission / not-found / not-directory 等，文案直接展示宿主给的 message。
      this.errorText = e instanceof ApiError ? e.userText() : ('读取目录失败：' + (e as Error).message);
    } finally {
      this.loading = false;
    }
  }

  build() {
    Column() {
      Row() {
        Button('‹ 返回')
          .height(36)
          .backgroundColor(Color.Transparent)
          .fontColor('#1565C0')
          .onClick(() => {
            router.back();
          })
        Text('文件')
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 8, right: 12, top: 10, bottom: 6 })

      if (this.listing) {
        // 面包屑：点任意一级跳回该级目录
        Scroll() {
          Row() {
            ForEach(this.listing.crumbs, (c: DirCrumb, idx: number) => {
              Row() {
                if (idx > 0) {
                  Text(' / ')
                    .fontSize(13)
                    .fontColor('#999999')
                }
                Text(c.name)
                  .fontSize(13)
                  .fontColor('#1565C0')
                  .onClick(() => {
                    void this.load(c.path);
                  })
              }
            }, (c: DirCrumb) => c.path)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 6 })
      }

      if (this.errorText) {
        Text(this.errorText)
          .fontSize(13)
          .fontColor('#B00020')
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 6 })
      }

      if (this.loading && !this.listing) {
        Text('正在读取目录…')
          .fontSize(14)
          .fontColor('#666666')
          .margin({ top: 40 })
      } else if (this.listing) {
        if (this.listing.truncated) {
          Text('目录内容过多，只显示了前一部分')
            .fontSize(12)
            .fontColor('#EF6C00')
            .width('100%')
            .padding({ left: 16, bottom: 4 })
        }
        List() {
          ForEach(this.listing.entries, (e: DirEntry) => {
            ListItem() {
              Row() {
                Text(e.kind === 'folder' ? '▸' : '·')
                  .fontSize(16)
                  .fontColor(e.kind === 'folder' ? '#1565C0' : '#999999')
                  .width(22)
                Column() {
                  Text(e.name)
                    .fontSize(15)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  if (e.kind === 'file') {
                    Text(`${formatSize(e.size)}  ${formatTime(e.modified)}`)
                      .fontSize(11)
                      .fontColor('#999999')
                      .margin({ top: 2 })
                  }
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 9, bottom: 9 })
            }
            .onClick(() => {
              if (e.kind === 'folder') {
                void this.load(e.path);
              }
            })
          }, (e: DirEntry) => e.path)
        }
        .layoutWeight(1)
        .width('100%')
        .divider({ strokeWidth: 0.5, color: '#E0E0E0' })
      }
    }
    .width('100%')
    .height('100%')
  }
}
