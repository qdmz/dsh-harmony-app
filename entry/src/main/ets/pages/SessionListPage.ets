/**
 * 会话列表页。
 *
 * 数据：GET /api/mobile/v1/sessions（rev 条件刷新，没变只回 unchanged，不闪屏）。
 *  - 冷启动先画本地缓存，再拉真数据。
 *  - 设备事件流 /events/stream 的 device/list-changed、device/session-activity 帧触发即时重拉；
 *    流不可用时 15 秒一次条件刷新，流正常时退到 60 秒兜底。
 *  - 行状态全部取宿主字段：running（进行中）、pendingInteraction（待审批/待回答）、
 *    lastTurnError（上一轮出错）、completed（有新回复未读）、pinned（置顶）、scheduled（有定时任务）。
 *  - 空会话（blank）与子代理会话（origin=subagent）不进列表；运行中的空会话保留。
 *  - 长按：置顶/取消置顶、归档/恢复、复制 ID。归档运行中的会话需确认「停止并归档」。
 *  - 列表变化时（App 不在前台）发本地通知：完成 / 出错 / 待处理。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient, SseConnection } from '../common/ApiClient';
import { ApiError, DeviceIdentity, HostSession, SessionListResult, SessionSummary, WorkspaceRef } from '../common/Models';
import { getCurrentWorkspace, loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { loadSessions, saveSessions } from '../common/ChatCache';
import { ensurePermission, isNotifyEnabled, notifyListChanges } from '../common/Notifier';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { baseName, copyText, formatRelative } from '../common/Util';
import { markdownToPlain } from '../common/Markdown';
import { updateCards } from '../common/CardData';

const FAST_POLL_MS: number = 15000;
const SLOW_POLL_MS: number = 60000;

@Entry
@Component
struct SessionListPage {
  @State sessions: SessionSummary[] = [];
  @State archived: SessionSummary[] = [];
  @State showArchived: boolean = false;
  @State loading: boolean = true;
  @State errorText: string = '';
  @State hostName: string = '';
  @State query: string = '';
  @State streamLive: boolean = false;
  @State creating: boolean = false;
  @State pulling: boolean = false;
  private client: ApiClient | null = null;
  private revision: string = '';
  private timer: number = -1;
  private pollMs: number = 0;
  private events: SseConnection | null = null;
  private eventsGen: number = 0;
  private eventsRetry: number = -1;
  private refreshTimer: number = -1;
  private refreshing: boolean = false;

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
    const cached: SessionSummary[] = loadSessions(ctx);
    if (cached.length > 0) {
      this.sessions = cached;
      this.loading = false;
    }
    const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, 'HarmonyOS 手机');
    this.client = new ApiClient(ctx, session, identity, (s: HostSession) => {
      void saveHostSession(ctx, s);
    });
    await this.refresh();
    this.setPoll(FAST_POLL_MS);
    this.openEvents();
    if (await isNotifyEnabled(ctx)) {
      void ensurePermission(ctx);
    }
  }

  onPageShow(): void {
    if (this.client) {
      // 从聊天页回来：已读状态、标题可能变了
      this.revision = '';
      void this.refresh();
      if (this.events === null) {
        this.openEvents();
      }
    }
  }

  aboutToDisappear(): void {
    this.setPoll(0);
    this.closeEvents();
    if (this.eventsRetry >= 0) {
      clearTimeout(this.eventsRetry);
      this.eventsRetry = -1;
    }
  }

  private setPoll(ms: number): void {
    if (this.pollMs === ms) {
      return;
    }
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
    this.pollMs = ms;
    if (ms > 0) {
      this.timer = setInterval(() => {
        void this.refresh();
      }, ms);
    }
  }

  /* ── 设备事件流：列表变化的即时信号 ─────────────────────────────── */

  private openEvents(): void {
    if (!this.client) {
      return;
    }
    this.closeEvents();
    this.eventsGen += 1;
    const gen: number = this.eventsGen;
    void this.client.openEventsStream({
      onPayload: (payload: Record<string, Object>) => {
        if (gen !== this.eventsGen) {
          return;
        }
        if (!this.streamLive) {
          this.streamLive = true;
          this.setPoll(SLOW_POLL_MS);
        }
        const type: string = typeof payload['type'] === 'string' ? payload['type'] as string : '';
        if (type === 'device/list-changed' || type === 'device/session-activity' || type === 'device/event') {
          this.scheduleRefresh();
        }
      },
      onError: (message: string) => {
        if (gen === this.eventsGen) {
          this.onEventsDown();
        }
      },
      onClose: () => {
        if (gen === this.eventsGen) {
          this.onEventsDown();
        }
      }
    }).then((conn: SseConnection) => {
      if (gen !== this.eventsGen) {
        conn.close();
        return;
      }
      this.events = conn;
    }).catch(() => {
      if (gen === this.eventsGen) {
        this.onEventsDown();
      }
    });
  }

  private onEventsDown(): void {
    this.closeEvents();
    this.streamLive = false;
    this.setPoll(FAST_POLL_MS);
    if (this.eventsRetry < 0) {
      this.eventsRetry = setTimeout(() => {
        this.eventsRetry = -1;
        this.openEvents();
      }, 20000 + Math.round(Math.random() * 10000));
    }
  }

  private closeEvents(): void {
    if (this.events) {
      this.events.close();
      this.events = null;
    }
  }

  private scheduleRefresh(): void {
    if (this.refreshTimer >= 0) {
      return;
    }
    this.refreshTimer = setTimeout(() => {
      this.refreshTimer = -1;
      void this.refresh();
    }, 400);
  }

  /* ── 数据 ───────────────────────────────────────────────────── */

  async refresh(): Promise<void> {
    if (!this.client || this.refreshing) {
      return;
    }
    this.refreshing = true;
    try {
      const result: SessionListResult = await this.client.getSessions(this.revision);
      this.errorText = '';
      if (!result.unchanged) {
        const prev: SessionSummary[] = this.sessions;
        this.sessions = result.items;
        this.revision = result.revision;
        saveSessions(this.ctx(), result.items);
        void notifyListChanges(this.ctx(), prev, result.items);
        updateCards(this.ctx(), this.hostName, result.items);
      }
      if (this.showArchived) {
        this.archived = await this.client.getArchivedSessions();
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
      this.refreshing = false;
    }
  }

  private visibleSessions(): SessionSummary[] {
    const src: SessionSummary[] = this.showArchived ? this.archived : this.sessions;
    const q: string = this.query.trim().toLowerCase();
    const list: SessionSummary[] = src.filter((s: SessionSummary) => {
      if (s.origin === 'subagent') {
        return false;
      }
      if (s.blank && !s.running) {
        return false;
      }
      if (!q) {
        return true;
      }
      const hay: string = `${s.title ? s.title : ''} ${s.cwd ? s.cwd : ''} ${s.sessionId}`.toLowerCase();
      return hay.indexOf(q) >= 0;
    });
    return list.sort((a: SessionSummary, b: SessionSummary) => {
      const pa: number = a.pinned ? 1 : 0;
      const pb: number = b.pinned ? 1 : 0;
      if (pa !== pb) {
        return pb - pa;
      }
      if (b.updatedAt !== a.updatedAt) {
        return b.updatedAt - a.updatedAt;
      }
      return a.sessionId < b.sessionId ? -1 : 1;
    });
  }

  private keyOf(s: SessionSummary): string {
    return `${s.sessionId}|${s.title}|${s.running}|${s.completed}|${s.pinned ? 1 : 0}|${s.pendingInteraction ?
      s.pendingInteraction : ''}|${s.updatedAt}|${s.lastTurnError ? 1 : 0}|${s.lastMessage ? 1 : 0}`;
  }

  private previewOf(s: SessionSummary): string {
    if (!s.lastMessage || !s.lastMessage.text) {
      return '';
    }
    return markdownToPlain(s.lastMessage.text).split('\n').join(' ');
  }

  private badgeText(s: SessionSummary): string {
    if (s.pendingInteraction === 'approval') {
      return '待审批';
    }
    if (s.pendingInteraction === 'question' || s.pendingInteraction === 'plan-review') {
      return '待回答';
    }
    if (s.running) {
      return '进行中';
    }
    if (s.lastTurnError) {
      return '出错';
    }
    if (s.completed) {
      return '新回复';
    }
    return '';
  }

  private badgeColor(s: SessionSummary): ResourceColor {
    if (s.pendingInteraction) {
      return $r('app.color.warning');
    }
    if (s.running) {
      return $r('app.color.accent');
    }
    if (s.lastTurnError) {
      return $r('app.color.danger');
    }
    return $r('app.color.success');
  }

  private badgeBg(s: SessionSummary): ResourceColor {
    if (s.pendingInteraction) {
      return $r('app.color.warning_surface');
    }
    if (s.running) {
      return $r('app.color.accent_surface');
    }
    if (s.lastTurnError) {
      return $r('app.color.danger_surface');
    }
    return $r('app.color.success_surface');
  }

  private openChat(s: SessionSummary): void {
    router.pushUrl({
      url: 'pages/ChatPage',
      params: { 'sessionId': s.sessionId, 'title': s.title ? s.title : '会话', 'running': s.running }
    });
  }

  async createSession(): Promise<void> {
    if (!this.client || this.creating) {
      return;
    }
    this.creating = true;
    try {
      // 本机记住的「当前工作区」（工作区页切换）作为新会话的工作目录；没选就用宿主默认。
      const cur: WorkspaceRef | null = await getCurrentWorkspace(getContext(this) as common.UIAbilityContext);
      const id: string = await this.client.newSession(cur !== null && cur.path ? cur.path : '');
      this.revision = '';
      router.pushUrl({ url: 'pages/ChatPage', params: { 'sessionId': id, 'title': '新会话' } });
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : '新建会话失败' });
    } finally {
      this.creating = false;
    }
  }

  async togglePin(s: SessionSummary): Promise<void> {
    if (!this.client) {
      return;
    }
    try {
      await this.client.setPinned(s.sessionId, !s.pinned);
      this.revision = '';
      await this.refresh();
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : '操作失败' });
    }
  }

  async toggleArchive(s: SessionSummary, stopActivity: boolean): Promise<void> {
    if (!this.client) {
      return;
    }
    const archiving: boolean = !this.showArchived;
    try {
      await this.client.setArchived(s.sessionId, archiving, stopActivity);
      promptAction.showToast({ message: archiving ? '已归档' : '已恢复' });
      this.revision = '';
      await this.refresh();
      if (this.showArchived) {
        this.archived = await this.client.getArchivedSessions();
      }
    } catch (e) {
      if (archiving && !stopActivity && e instanceof ApiError &&
        (e.code === 'workspace/session-active' || e.code === 'session-active')) {
        const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
          title: '会话正在运行',
          message: '归档前需要先停止它当前的任务。要停止并归档吗？',
          buttons: [
            { text: '取消', color: '#7A7D83' },
            { text: '停止并归档', color: '#B3261E' }
          ]
        });
        if (res.index === 1) {
          await this.toggleArchive(s, true);
        }
        return;
      }
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : '操作失败' });
    }
  }

  async switchArchived(on: boolean): Promise<void> {
    this.showArchived = on;
    if (on && this.client) {
      try {
        this.archived = await this.client.getArchivedSessions();
      } catch (e) {
        this.errorText = e instanceof ApiError ? e.userText() : '读取归档失败';
      }
    }
  }

  @Builder
  rowMenu(s: SessionSummary) {
    Menu() {
      if (!this.showArchived) {
        MenuItem({ content: s.pinned ? '取消置顶' : '置顶' })
          .onClick(() => {
            void this.togglePin(s);
          })
      }
      MenuItem({ content: this.showArchived ? '恢复' : '归档' })
        .onClick(() => {
          void this.toggleArchive(s, false);
        })
      MenuItem({ content: '复制会话 ID' })
        .onClick(() => {
          copyText(s.sessionId, '会话 ID 已复制');
        })
    }
  }

  @Builder
  tab(label: string, on: boolean, archived: boolean) {
    Text(label)
      .fontSize(FontSize.COMPACT)
      .fontWeight(on ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(on ? $r('app.color.text_primary') : $r('app.color.text_tertiary'))
      .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
      .backgroundColor(on ? $r('app.color.selection') : Color.Transparent)
      .borderRadius(Radius.CHIP)
      .onClick(() => {
        void this.switchArchived(archived);
      })
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Column() {
        Row() {
          Column() {
            Text('会话')
              .fontSize(FontSize.PAGE_TITLE)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
            Row() {
              Circle()
                .width(6)
                .height(6)
                .fill(this.errorText ? $r('app.color.danger') :
                  (this.streamLive ? $r('app.color.success') : $r('app.color.text_tertiary')))
              Text(this.hostName)
                .fontSize(FontSize.CAPTION)
                .fontColor($r('app.color.text_tertiary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .margin({ left: Space.XS })
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          Text('工作区')
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.text_primary'))
            .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CHIP)
            .margin({ right: Space.XS })
            .onClick(() => {
              router.pushUrl({ url: 'pages/WorkspacesPage' });
            })
          Text('文件')
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.text_primary'))
            .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CHIP)
            .onClick(() => {
              router.pushUrl({ url: 'pages/FilesPage' });
            })
          Text('网页版')
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.text_primary'))
            .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CHIP)
            .margin({ left: Space.XS })
            .onClick(() => {
              router.pushUrl({ url: 'pages/HostWebPage' });
            })
          Text('⚙')
            .fontSize(20)
            .fontColor($r('app.color.text_primary'))
            .width(Size.ICON_HIT)
            .height(Size.ICON_HIT)
            .textAlign(TextAlign.Center)
            .margin({ left: Space.XS })
            .onClick(() => {
              router.pushUrl({ url: 'pages/SettingsPage' });
            })
        }
        .width('100%')
        .height(Size.HEADER + 8)
        .padding({ left: Space.PAGE, right: Space.S })

        Search({ placeholder: '搜索标题、目录或 ID', value: this.query })
          .height(Size.INLINE)
          .backgroundColor($r('app.color.field'))
          .margin({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
          .onChange((v: string) => {
            this.query = v;
          })

        Row() {
          this.tab('全部', !this.showArchived, false)
          this.tab('已归档', this.showArchived, true)
        }
        .width('100%')
        .padding({ left: Space.PAGE - Space.XS, right: Space.PAGE, bottom: Space.XS })

        if (this.errorText) {
          Text(this.errorText)
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.danger'))
            .width('100%')
            .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.XS })
        }

        if (this.loading && this.sessions.length === 0) {
          LoadingProgress()
            .width(28)
            .height(28)
            .color($r('app.color.text_tertiary'))
            .margin({ top: 48 })
        } else if (this.visibleSessions().length === 0) {
          Text(this.showArchived ? '没有已归档的会话' :
            (this.query ? '没有匹配的会话' : '还没有会话。点右下角「新建」，或在电脑上开一个会话。'))
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 48 })
            .padding({ left: Space.XXL, right: Space.XXL })
            .textAlign(TextAlign.Center)
        } else {
          Refresh({ refreshing: $$this.pulling }) {
            List() {
              ForEach(this.visibleSessions(), (s: SessionSummary) => {
                ListItem() {
                  Column() {
                    Row() {
                      if (s.pinned) {
                        Text('📌')
                          .fontSize(FontSize.CAPTION)
                          .margin({ right: Space.XS })
                      }
                      if (s.scheduled) {
                        Text('⏰')
                          .fontSize(FontSize.CAPTION)
                          .margin({ right: Space.XS })
                      }
                      Text(s.title ? s.title : '（无标题会话）')
                        .fontSize(FontSize.TITLE)
                        .fontWeight(FontWeight.Medium)
                        .fontColor($r('app.color.text_primary'))
                        .layoutWeight(1)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      if (this.badgeText(s)) {
                        Text(this.badgeText(s))
                          .fontSize(FontSize.MICRO)
                          .fontColor(this.badgeColor(s))
                          .backgroundColor(this.badgeBg(s))
                          .borderRadius(Radius.BADGE)
                          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                          .margin({ left: Space.XS })
                      }
                      Text(formatRelative(s.updatedAt))
                        .fontSize(FontSize.CAPTION)
                        .fontColor($r('app.color.text_tertiary'))
                        .margin({ left: Space.S })
                    }
                    .width('100%')
                    if (this.previewOf(s)) {
                      Text(this.previewOf(s))
                        .fontSize(FontSize.COMPACT)
                        .fontColor($r('app.color.text_secondary'))
                        .maxLines(2)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .margin({ top: Space.XS })
                        .width('100%')
                    }
                    if (s.cwd) {
                      Text(baseName(s.cwd))
                        .fontSize(FontSize.CAPTION)
                        .fontColor($r('app.color.text_tertiary'))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .margin({ top: Space.XS })
                    }
                  }
                  .width('100%')
                  .constraintSize({ minHeight: Size.ROW_DOUBLE })
                  .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M, bottom: Space.M })
                  .alignItems(HorizontalAlign.Start)
                }
                .onClick(() => {
                  this.openChat(s);
                })
                .bindContextMenu(this.rowMenu(s), ResponseType.LongPress)
              }, (s: SessionSummary) => this.keyOf(s))
            }
            .width('100%')
            .height('100%')
            .divider({ strokeWidth: 0.5, color: $r('app.color.divider'), startMargin: Space.PAGE, endMargin: Space.PAGE })
          }
          .layoutWeight(1)
          .onRefreshing(() => {
            this.revision = '';
            void this.refresh().then(() => {
              this.pulling = false;
            });
          })
        }
      }
      .width('100%')
      .height('100%')

      if (!this.showArchived) {
        Button(this.creating ? '创建中…' : '＋ 新建', { type: ButtonType.Capsule })
          .height(Size.ROW_STD)
          .padding({ left: Space.XL, right: Space.XL })
          .fontSize(FontSize.ROW)
          .fontColor($r('app.color.text_on_accent'))
          .backgroundColor($r('app.color.accent'))
          .shadow({ radius: 12, color: $r('app.color.scrim'), offsetY: 4 })
          .margin({ right: Space.XL, bottom: Space.XL })
          .enabled(!this.creating)
          .onClick(() => {
            void this.createSession();
          })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg'))
  }
}
