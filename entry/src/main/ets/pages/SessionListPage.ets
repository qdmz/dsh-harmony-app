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
 *  - 多宿主：本页绑定 Store 的当前宿主；从设置切回时若当前宿主变了，整页重绑
 *    （清旧列表/事件流，画新宿主自己的缓存），不残留旧宿主会话。标题下宿主名可点进设置切换。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient, SseConnection } from '../common/ApiClient';
import {
  ApiError, DeviceIdentity, HostSession, SessionListResult, SessionSummary, WorkspaceItem, WorkspaceRef
} from '../common/Models';
import {
  getCurrentWorkspace, listHostSessions, loadHostSession, loadOrCreateDeviceIdentity, saveHostSession
} from '../common/Store';
import { loadSessions, saveSessions } from '../common/ChatCache';
import { ensurePermission, isNotifyEnabled, notifyListChanges } from '../common/Notifier';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { baseName, copyText, formatRelative } from '../common/Util';
import { markdownToPlain } from '../common/Markdown';
import { updateCards } from '../common/CardData';
import { EmptyState } from '../components/Ui';
import { T } from '../common/I18n';
import { GroupCreateSheet } from '../components/GroupSheet';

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
  // 1.0.6：移动会话到另一个工作区
  @State showMoveSheet: boolean = false;
  /** 1.0.7：拉一个群底部弹层。 */
  @State showGroupSheet: boolean = false;
  /** 1.0.9：左侧抽屉菜单（与安卓版一致的导航，原顶部一排功能 chip 撤掉）。 */
  @State showDrawer: boolean = false;
  @State moveWorkspaces: WorkspaceItem[] = [];
  @State moveLoading: boolean = false;
  @State moveError: string = '';
  @State moveTitle: string = '';
  private moveSessionId: string = '';
  private client: ApiClient | null = null;
  /** 本页当前绑定的宿主 instanceId；切回本页时与 Store 的当前宿主比对，不同就重绑。 */
  private hostId: string = '';
  private revision: string = '';
  private timer: number = -1;
  private pollMs: number = 0;
  private events: SseConnection | null = null;
  private eventsGen: number = 0;
  private eventsRetry: number = -1;
  private refreshTimer: number = -1;
  private refreshing: boolean = false;
  /** 正在刷新的宿主；切宿主后新宿主的刷新不被旧宿主的在途刷新挡住。 */
  private refreshingHostId: string = '';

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
    await this.bindHost(session);
    if (await isNotifyEnabled(ctx)) {
      void ensurePermission(ctx);
    }
  }

  /**
   * 把本页绑到一台宿主：清掉上一台的列表/归档/revision/事件流，
   * 先画这台宿主自己的缓存，再拉真数据。首次进入与切换宿主后切回都走这里，
   * 保证不残留旧宿主的会话。
   */
  private async bindHost(session: HostSession): Promise<void> {
    const ctx = this.ctx();
    this.closeEvents();
    if (this.eventsRetry >= 0) {
      clearTimeout(this.eventsRetry);
      this.eventsRetry = -1;
    }
    this.hostId = session.instanceId;
    this.hostName = session.hostName ? session.hostName : session.instanceId;
    this.revision = '';
    this.errorText = '';
    this.archived = [];
    this.showArchived = false;
    this.query = '';
    this.streamLive = false;
    const cached: SessionSummary[] = loadSessions(ctx, session.instanceId);
    this.sessions = cached;
    this.loading = cached.length === 0;
    const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, 'HarmonyOS 手机');
    this.client = new ApiClient(ctx, session, identity, (s: HostSession) => {
      void saveHostSession(ctx, s);
    });
    await this.refresh();
    this.setPoll(FAST_POLL_MS);
    this.openEvents();
  }

  onPageShow(): void {
    if (!this.client) {
      return;
    }
    void this.checkHostOnShow();
  }

  /** 切回本页：当前宿主变了（在设置里切换/配对了另一台）就重绑；没变只刷新。 */
  private async checkHostOnShow(): Promise<void> {
    const session: HostSession | null = await loadHostSession(this.ctx());
    if (!session) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    if (session.instanceId !== this.hostId) {
      await this.bindHost(session);
      return;
    }
    // 从聊天页回来：已读状态、标题可能变了
    this.revision = '';
    void this.refresh();
    if (this.pollMs === 0) {
      this.setPoll(this.streamLive ? SLOW_POLL_MS : FAST_POLL_MS);
    }
    if (this.events === null) {
      this.openEvents();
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
    if (!this.client || (this.refreshing && this.refreshingHostId === this.hostId)) {
      return;
    }
    // 记下发起时的宿主：刷新途中切了宿主，旧宿主的结果不许写进新宿主的列表/缓存。
    const client: ApiClient = this.client;
    const hid: string = this.hostId;
    this.refreshing = true;
    this.refreshingHostId = hid;
    try {
      const result: SessionListResult = await client.getSessions(this.revision);
      if (hid !== this.hostId) {
        return;
      }
      this.errorText = '';
      if (!result.unchanged) {
        const prev: SessionSummary[] = this.sessions;
        this.sessions = result.items;
        this.revision = result.revision;
        saveSessions(this.ctx(), hid, result.items);
        void notifyListChanges(this.ctx(), prev, result.items);
        // 桌面卡片只跟当前宿主：本页还绑着旧宿主在后台刷时，不许把卡片翻回旧宿主。
        const cur: HostSession | null = await loadHostSession(this.ctx());
        if (cur && cur.instanceId === hid && hid === this.hostId) {
          updateCards(this.ctx(), this.hostName, result.items);
        }
      }
      if (this.showArchived) {
        const archived: SessionSummary[] = await client.getArchivedSessions();
        if (hid === this.hostId) {
          this.archived = archived;
        }
      }
    } catch (e) {
      if (hid !== this.hostId) {
        return;
      }
      if (e instanceof ApiError) {
        this.errorText = e.userText();
        if (e.httpStatus === 401) {
          // 凭据吊销/过期：宿主明确说不要盲目重连。
          const cur: HostSession | null = await loadHostSession(this.ctx());
          if (!cur || cur.instanceId !== hid) {
            // 这台已被切换走/删除（本页还在后台拿旧 client 刷）：静默停掉，
            // 切回本页时 checkHostOnShow 会重绑到当前宿主。
            this.setPoll(0);
            this.closeEvents();
          } else {
            const hosts: HostSession[] = await listHostSessions(this.ctx());
            if (hosts.length <= 1) {
              router.replaceUrl({ url: 'pages/PairPage' });
            } else {
              // 多台时停轮询并提示去设置切换/重新配对，不把人困在配对页回不来。
              this.errorText = T('this_computers_credential_is_no');
              this.setPoll(0);
              this.closeEvents();
            }
          }
        }
      } else {
        this.errorText = T('refresh_failed') + (e as Error).message;
      }
    } finally {
      if (this.refreshingHostId === hid) {
        this.loading = false;
        this.refreshing = false;
        this.refreshingHostId = '';
      }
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
      return T('awaiting_approval');
    }
    if (s.pendingInteraction === 'question' || s.pendingInteraction === 'plan-review') {
      return T('awaiting_answer');
    }
    if (s.running) {
      return T('in_progress');
    }
    if (s.lastTurnError) {
      return T('error_2');
    }
    if (s.completed) {
      return T('new_reply_2');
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
      params: { 'sessionId': s.sessionId, 'title': s.title ? s.title : T('session'), 'running': s.running }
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
      router.pushUrl({ url: 'pages/ChatPage', params: { 'sessionId': id, 'title': T('new_session') } });
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('couldn_t_create_session') });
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
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('operation_failed') });
    }
  }

  async toggleArchive(s: SessionSummary, stopActivity: boolean): Promise<void> {
    if (!this.client) {
      return;
    }
    const archiving: boolean = !this.showArchived;
    try {
      await this.client.setArchived(s.sessionId, archiving, stopActivity);
      promptAction.showToast({ message: archiving ? T('archived') : T('resumed') });
      this.revision = '';
      await this.refresh();
      if (this.showArchived) {
        this.archived = await this.client.getArchivedSessions();
      }
    } catch (e) {
      if (archiving && !stopActivity && e instanceof ApiError &&
        (e.code === 'workspace/session-active' || e.code === 'session-active')) {
        const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
          title: T('session_running'),
          message: T('its_current_task_must_be_stopped'),
          buttons: [
            { text: T('cancel'), color: '#7A7D83' },
            { text: T('stop_and_archive'), color: '#B3261E' }
          ]
        });
        if (res.index === 1) {
          await this.toggleArchive(s, true);
        }
        return;
      }
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('operation_failed') });
    }
  }

  async switchArchived(on: boolean): Promise<void> {
    this.showArchived = on;
    if (on && this.client) {
      try {
        this.archived = await this.client.getArchivedSessions();
      } catch (e) {
        this.errorText = e instanceof ApiError ? e.userText() : T('couldn_t_read_archive');
      }
    }
  }

  /** 1.0.6：移动会话（宿主 workspace.insertSessionBefore，桌面与手机共享工作区归属）。 */
  async openMove(s: SessionSummary): Promise<void> {
    if (!this.client) {
      return;
    }
    this.moveSessionId = s.sessionId;
    this.moveTitle = s.title;
    this.moveError = '';
    this.moveWorkspaces = [];
    this.moveLoading = true;
    this.showMoveSheet = true;
    try {
      this.moveWorkspaces = await this.client.getWorkspaces(false);
      if (this.moveWorkspaces.length === 0) {
        this.moveError = T('no_workspaces_on_the_computer_yet');
      }
    } catch (e) {
      this.moveError = e instanceof ApiError ? e.userText() : (T('couldn_t_read_workspaces') + (e as Error).message);
    } finally {
      this.moveLoading = false;
    }
  }

  async moveTo(ws: WorkspaceItem): Promise<void> {
    if (!this.client || !this.moveSessionId) {
      return;
    }
    try {
      await this.client.moveSession(ws.workspaceId, this.moveSessionId);
      this.showMoveSheet = false;
      promptAction.showToast({ message: T('moved_to') + (ws.title ? ws.title : baseName(ws.path ? ws.path : ws.workspaceId)) + '」' });
      this.revision = '';
      await this.refresh();
    } catch (e) {
      this.moveError = e instanceof ApiError ? e.userText() : (T('move_failed') + (e as Error).message);
    }
  }

  @Builder
  moveSheet() {
    Column() {
      Text(T('move_to_workspace'))
        .fontSize(FontSize.HEADER)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .width('100%')
      Text(this.moveTitle)
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_tertiary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: Space.XS, bottom: Space.S })
      if (this.moveLoading) {
        LoadingProgress().width(24).height(24).color($r('app.color.text_tertiary'))
      }
      if (this.moveError) {
        Text(this.moveError)
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.danger'))
          .width('100%')
      }
      List() {
        ForEach(this.moveWorkspaces, (w: WorkspaceItem) => {
          ListItem() {
            Column() {
              Text(w.title ? w.title : baseName(w.path ? w.path : w.workspaceId))
                .fontSize(FontSize.ROW)
                .fontColor($r('app.color.text_primary'))
              if (w.path) {
                Text(w.path)
                  .fontSize(FontSize.CAPTION)
                  .fontColor($r('app.color.text_tertiary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding({ top: Space.S, bottom: Space.S })
            .onClick(() => {
              void this.moveTo(w);
            })
          }
        }, (w: WorkspaceItem) => w.workspaceId)
      }
      .layoutWeight(1)
      .divider({ strokeWidth: 0.5, color: $r('app.color.divider') })
    }
    .width('100%')
    .height('100%')
    .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
    .backgroundColor($r('app.color.surface'))
  }

  @Builder
  rowMenu(s: SessionSummary) {
    Menu() {
      if (!this.showArchived) {
        MenuItem({ content: s.pinned ? T('unpin') : T('pin') })
          .onClick(() => {
            void this.togglePin(s);
          })
      }
      MenuItem({ content: this.showArchived ? T('resume') : T('archive') })
        .onClick(() => {
          void this.toggleArchive(s, false);
        })
      if (!this.showArchived) {
        MenuItem({ content: T('move_to_workspace_2') })
          .onClick(() => {
            void this.openMove(s);
          })
      }
      MenuItem({ content: T('copy_session_id') })
        .onClick(() => {
          copyText(s.sessionId, T('session_id_copied'));
        })
    }
  }

  @Builder
  groupSheet() {
    GroupCreateSheet({
      onCreated: (groupId: string) => {
        this.showGroupSheet = false;
        router.pushUrl({ url: 'pages/GroupPage', params: { 'groupId': groupId } });
      }
    })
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

  @Builder
  drawerGroup(title: string) {
    Text(title)
      .fontSize(FontSize.SECTION)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
      .padding({ left: Space.XL, right: Space.L, top: Space.L, bottom: Space.XS })
  }

  /** 抽屉菜单一行；url 为空表示当前页（只关抽屉），'group' 表示打开拉群弹层。 */
  @Builder
  drawerItem(icon: string, label: string, url: string) {
    Row() {
      Text(icon)
        .fontSize(17)
        .width(32)
        .textAlign(TextAlign.Center)
      Text(label)
        .fontSize(FontSize.BODY)
        .fontWeight(url === '' ? FontWeight.Medium : FontWeight.Normal)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(Size.ROW_STD)
    .padding({ left: Space.L, right: Space.L })
    .backgroundColor(url === '' ? $r('app.color.selection') : Color.Transparent)
    .borderRadius(Radius.ROW)
    .onClick(() => {
      this.showDrawer = false;
      if (url === 'group') {
        this.showGroupSheet = true;
      } else if (url !== '') {
        router.pushUrl({ url: url });
      }
    })
  }

  /** 左侧抽屉菜单：分组与条目对齐安卓版（工作 / 宿主管理 / 其它）。 */
  @Builder
  drawer() {
    Row() {
      Column() {
        Column() {
          Text(T('dsh_mobile'))
            .fontSize(FontSize.HEADER)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Text(this.hostName)
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: Space.XS })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: Space.XL, right: Space.L, top: Space.XXL, bottom: Space.S })

        Scroll() {
          Column() {
            this.drawerGroup(T('nav_work'))
            this.drawerItem('💬', T('session'), '')
            this.drawerItem('👥', T('nav_groups'), 'group')
            this.drawerItem('📁', T('workspace'), 'pages/WorkspacesPage')
            this.drawerItem('🗂', T('files_2'), 'pages/FilesPage')
            this.drawerItem('🧩', T('sync_extensions'), 'pages/ExtensionsPage')
            this.drawerItem('⭐', T('sync_favorites_short'), 'pages/FavoritesPage')
            this.drawerItem('📦', T('nav_artifacts'), 'pages/ArtifactsPage')
            this.drawerItem('🌐', T('web_ui'), 'pages/HostWebPage')
            this.drawerItem('🖥', T('server_browser'), 'pages/ServerBrowserPage')
            this.drawerItem('⌨', T('terminal'), 'pages/TerminalPage')
            this.drawerItem('🔑', T('credentials'), 'pages/CredentialsPage')
            this.drawerItem('🔗', T('connectors'), 'pages/ConnectorsPage')
            this.drawerItem('⏰', T('schedules'), 'pages/AutomationPage')
            this.drawerGroup(T('nav_host'))
            this.drawerItem('🤖', T('ag_agent_management'), 'pages/AgentsPage')
            this.drawerItem('🔌', T('plugins'), 'pages/PluginsPage')
            this.drawerItem('🧠', T('model_channels'), 'pages/ChannelsPage')
            this.drawerItem('✉', T('message_channels'), 'pages/MsgChannelsPage')
            this.drawerItem('🐧', T('nav_qq_bot'), 'pages/QqBotPage')
            this.drawerItem('🔌', T('sync_mcp_servers'), 'pages/McpPage')
            this.drawerItem('📚', T('sync_skills_presets'), 'pages/SkillsPage')
            this.drawerItem('🎛', T('host_settings'), 'pages/HostSettingsPage')
            this.drawerGroup(T('nav_more'))
            this.drawerItem('🧪', T('api_console'), 'pages/ApiConsolePage')
            this.drawerItem('🔄', T('sync_device_sync'), 'pages/DeviceSyncPage')
            this.drawerItem('⚙', T('settings_2'), 'pages/SettingsPage')
            this.drawerItem('ℹ', T('about'), 'pages/AboutPage')
            Blank().height(Space.XL)
          }
          .width('100%')
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
      .width(288)
      .height('100%')
      .backgroundColor($r('app.color.surface'))
      .shadow({ radius: 24, color: $r('app.color.card_shadow'), offsetX: 4 })

      Blank()
        .layoutWeight(1)
        .height('100%')
        .backgroundColor($r('app.color.scrim'))
        .onClick(() => {
          this.showDrawer = false;
        })
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Column() {
        Row() {
          Text('☰')
            .fontSize(22)
            .fontColor($r('app.color.text_primary'))
            .width(Size.ICON_HIT)
            .height(Size.ICON_HIT)
            .textAlign(TextAlign.Center)
            .margin({ right: Space.XS })
            .onClick(() => {
              this.showDrawer = true;
            })
          Column() {
            Text(T('session'))
              .fontSize(FontSize.PAGE_TITLE)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
            Row() {
              Circle()
                .width(6)
                .height(6)
                .fill(this.errorText ? $r('app.color.danger') :
                  (this.streamLive ? $r('app.color.success') : $r('app.color.text_tertiary')))
              Text(this.hostName + ' ›')
                .fontSize(FontSize.CAPTION)
                .fontColor($r('app.color.text_tertiary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .margin({ left: Space.XS })
                .onClick(() => {
                  router.pushUrl({ url: 'pages/SettingsPage' });
                })
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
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

        Search({ placeholder: T('search_titles_folders_or_ids'), value: this.query })
          .height(Size.INLINE)
          .backgroundColor($r('app.color.field'))
          .margin({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
          .onChange((v: string) => {
            this.query = v;
          })

        Row() {
          this.tab(T('all'), !this.showArchived, false)
          this.tab(T('archived'), this.showArchived, true)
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
          EmptyState({
            glyph: this.query ? '⌕' : '✦',
            title: this.showArchived ? T('no_archived_sessions') : (this.query ? T('no_matching_sessions') : T('no_sessions_yet')),
            text: this.showArchived || this.query ? '' : T('tap_new_at_the_bottom_right_or_open')
          })
            .margin({ top: 24 })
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
                      Text(s.title ? s.title : T('untitled_session'))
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
            // 1.0.7 新视觉：会话列表放在一张大白卡里
            .backgroundColor($r('app.color.surface'))
            .borderRadius(Radius.GROUP)
            .clip(true)
            .contentEndOffset(88)
          }
          .padding({ left: Space.PAGE - Space.XS, right: Space.PAGE - Space.XS })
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
        Row({ space: Space.S }) {
          // 1.0.7：拉一个群（多 Agent 协作，底部弹层）
          Button(T('ag_pull_a_group'), { type: ButtonType.Capsule })
            .height(Size.ROW_STD)
            .padding({ left: Space.L, right: Space.L })
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.accent'))
            .backgroundColor($r('app.color.surface'))
            .border({ width: 1.5, color: $r('app.color.accent_border') })
            .shadow({ radius: 12, color: $r('app.color.card_shadow'), offsetY: 4 })
            .onClick(() => {
              this.showGroupSheet = true;
            })
          Button(this.creating ? T('creating') : T('new_3'), { type: ButtonType.Capsule })
            .height(Size.ROW_STD)
            .padding({ left: Space.XL, right: Space.XL })
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_on_accent'))
            .backgroundColor($r('app.color.accent'))
            .shadow({ radius: 12, color: $r('app.color.scrim'), offsetY: 4 })
            .enabled(!this.creating)
            .onClick(() => {
              void this.createSession();
            })
        }
        .margin({ right: Space.XL, bottom: Space.XL })
        .bindSheet(this.showGroupSheet, this.groupSheet(), {
          height: SheetSize.LARGE,
          dragBar: true,
          backgroundColor: $r('app.color.sheet_bg'),
          onDisappear: () => {
            this.showGroupSheet = false;
          }
        })
      }

      if (this.showDrawer) {
        this.drawer()
      }
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
    .bindSheet(this.showMoveSheet, this.moveSheet(), {
      height: SheetSize.MEDIUM,
      dragBar: true,
      onDisappear: () => {
        this.showMoveSheet = false;
      }
    })
  }
}
