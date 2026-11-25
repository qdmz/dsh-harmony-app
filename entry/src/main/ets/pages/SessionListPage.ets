/**
 * 会话列表页。
 *
 * 数据：GET /api/mobile/v1/sessions。宿主侧有修订号快照——带上次的 revision 去问，
 * 没变就只回 unchanged，本页保留旧列表不闪屏；每 15 秒条件刷新一次（与官方 App
 * 的列表保活节奏量级一致）。行上的状态全部取宿主给的字段：
 * running（进行中）、completed（有新回复未读）、pinned（置顶）、lastMessage（预览）。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import { ApiClient } from '../common/ApiClient';
import { ApiError, DeviceIdentity, HostSession, SessionListResult, SessionSummary } from '../common/Models';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';

@Entry
@Component
struct SessionListPage {
  @State sessions: SessionSummary[] = [];
  @State loading: boolean = true;
  @State errorText: string = '';
  @State hostName: string = '';
  private client: ApiClient | null = null;
  private revision: string = '';
  private timer: number = -1;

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
    this.hostName = session.hostName ? session.hostName : session.instanceId;
    const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, 'HarmonyOS 手机');
    this.client = new ApiClient(ctx, session, identity, (s: HostSession) => {
      void saveHostSession(ctx, s);
    });
    await this.refresh();
    this.timer = setInterval(() => {
      void this.refresh();
    }, 15000);
  }

  aboutToDisappear(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  async refresh(): Promise<void> {
    if (!this.client) {
      return;
    }
    try {
      const result: SessionListResult = await this.client.getSessions(this.revision);
      this.errorText = '';
      if (!result.unchanged) {
        this.sessions = result.items;
        this.revision = result.revision;
      }
    } catch (e) {
      if (e instanceof ApiError) {
        this.errorText = e.userText();
        if (e.httpStatus === 401) {
          // 凭据吊销/过期：宿主明确说不要盲目重连，送回配对页重扫码。
          router.replaceUrl({ url: 'pages/PairPage' });
        }
      } else {
        this.errorText = '刷新失败：' + (e as Error).message;
      }
    } finally {
      this.loading = false;
    }
  }

  build() {
    Column() {
      Row() {
        Text('会话')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .layoutWeight(1)
        Button('文件')
          .height(36)
          .onClick(() => {
            router.pushUrl({ url: 'pages/FilesPage' });
          })
        Button('刷新')
          .height(36)
          .margin({ left: 8 })
          .onClick(() => {
            void this.refresh();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 8 })

      Text(`已连接：${this.hostName}`)
        .fontSize(12)
        .fontColor('#666666')
        .width('100%')
        .padding({ left: 16, bottom: 6 })

      if (this.errorText) {
        Text(this.errorText)
          .fontSize(13)
          .fontColor('#B00020')
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 6 })
      }

      if (this.loading && this.sessions.length === 0) {
        Text('正在拉取会话…')
          .fontSize(14)
          .fontColor('#666666')
          .margin({ top: 40 })
      } else if (this.sessions.length === 0) {
        Text('还没有会话。在电脑上开一个会话后，这里会自动出现。')
          .fontSize(14)
          .fontColor('#666666')
          .margin({ top: 40 })
          .padding({ left: 32, right: 32 })
          .textAlign(TextAlign.Center)
      } else {
        List() {
          ForEach(this.sessions, (s: SessionSummary) => {
            ListItem() {
              Column() {
                Row() {
                  if (s.pinned) {
                    Text('置顶 ')
                      .fontSize(11)
                      .fontColor('#1565C0')
                  }
                  Text(s.title ? s.title : '（无标题会话）')
                    .fontSize(16)
                    .fontWeight(FontWeight.Medium)
                    .layoutWeight(1)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  if (s.running) {
                    Text('进行中')
                      .fontSize(11)
                      .fontColor('#FFFFFF')
                      .backgroundColor('#2E7D32')
                      .borderRadius(6)
                      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  } else if (s.completed) {
                    Text('有新回复')
                      .fontSize(11)
                      .fontColor('#FFFFFF')
                      .backgroundColor('#EF6C00')
                      .borderRadius(6)
                      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  }
                }
                .width('100%')
                if (s.lastMessage) {
                  Text(s.lastMessage.text ? s.lastMessage.text : '')
                    .fontSize(13)
                    .fontColor('#555555')
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .margin({ top: 4 })
                }
                Text(s.cwd)
                  .fontSize(11)
                  .fontColor('#999999')
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .margin({ top: 3 })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })
              .alignItems(HorizontalAlign.Start)
            }
            .onClick(() => {
              router.pushUrl({
                url: 'pages/ChatPage',
                params: { 'sessionId': s.sessionId, 'title': s.title }
              });
            })
          }, (s: SessionSummary) => s.sessionId)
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
