/**
 * 聊天页。
 *
 * 读：
 *  - 先画本地缓存（秒开），再按 afterSeq 增量补齐；缓存缺口过大（resyncRequired）时整窗重拉。
 *  - SSE /session/stream 订阅实时帧：assistant/chunk 文本增量、session/live-steps 过程清单、
 *    approval/* 与 question/* 交互卡、session/question-reply 问答回执、turn/* 轮次起止。
 *  - 断线：顶部横幅「连接中断，正在尝试重连」，指数退避 + 抖动自动重连（带 lastSeq 续传），
 *    重连期间 5 秒一次 afterSeq 轮询兜底（契约认可的等价通道）；45 秒收不到任何帧判死重连。
 *    每次开流有 generation，旧连接迟到的帧一律丢弃。
 *  - 往上翻到顶按 beforeSeq 补更早一页，并保持阅读位置不跳。
 *  - 离开时记下阅读位置（第一条可见消息 + 是否在底部），回来恢复。
 *
 * 写：
 *  - /session/send 必带 clientMessageId（宿主按它去重）；乐观上屏一条本地行，失败可原样重试
 *    （同一个 clientMessageId，不会让模型跑两遍）。运行中发送二选一：queue 排队（等本轮
 *    结束再发）或 steer 插话（立即打断当前轮次注入）；非运行中保持原发送（queue）。
 *  - 输入栏附件：系统图库选图，压缩后内联发送；模型选择随下一条消息带上（modelSelection）。
 *  - 审批 /approval/respond、提问 /question/respond、停止 /session/stop。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient, GetMessagesOpts, SseConnection } from '../common/ApiClient';
import {
  ApiError, ApprovalRequest, ArtifactState, AttachmentData, ChatMessage, ContentBlock, DeviceIdentity, HostSession,
  MessageImage, MessagesResult, ModelEffort, ModelEntry, ModelGroup, ModelSelection, ModelsInfo, OutgoingImage,
  QuestionAnswer, QuestionRequest, QueueItem, RunSummary, StepDetail, StopSummary, SubagentEntry, TurnFileChange,
  TurnStep
} from '../common/Models';
import {
  LastTurn, lastTurnOf, normalizeOutcome, parseArtifacts, parseChanges, parseQueueFrame, parseStopSummary,
  stopSummaryEmpty, summaryPaths
} from '../common/Extras';
import { SETTING_VOICE_MODE, VOICE_AUTO, VoiceCallbacks, VoiceSession } from '../common/Voice';
import { KEY_OPEN_SESSION } from '../common/ApprovalHub';
import { getSetting } from '../common/Store';
import { DiffView } from '../components/DiffView';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { b64urlEncode } from '../common/Bytes';
import { randomBytes } from '../common/E2ee';
import { CachedChat, getScrollMemo, loadChat, saveChat, ScrollMemo, setScrollMemo } from '../common/ChatCache';
import {
  chunkText, frameType, LiveStepsFrame, mergeLiveSteps, parseApproval, parseLiveSteps, parseQuestion,
  parseQuestionReply, seqOf
} from '../common/Frames';
import { setAttachmentFetcher } from '../common/ImageLoader';
import { loadImageForSend, pickImageUris } from '../common/MediaPick';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { addFavorite } from '../common/Favorites';
import { baseName, copyAiText, copyText, formatSize, prettyJson } from '../common/Util';
import { withAiMarkUi } from '../common/AiLabel';
import { MessageView, messageText } from '../components/MessageView';
import { ProcessView } from '../components/ProcessView';
import { StepDetailView } from '../components/StepDetailView';
import { ApprovalCard } from '../components/ApprovalCard';
import { QuestionCard } from '../components/QuestionCard';
import { MarkdownView } from '../components/MarkdownView';
import { AiTag } from '../components/Ui';
import { T, TF } from '../common/I18n';

interface ChatRouteParams {
  sessionId: string;
  title: string;
  running?: boolean;
}

interface ModelRow {
  group: ModelGroup;
  model: ModelEntry;
  key: string;
}

interface KeyedAttachment {
  image: OutgoingImage;
  key: string;
}

/**
 * 扩展卡片（1.0.9）：模型用 extension_present 工具在会话里声明一张卡
 * （args { extension, title, detail }，宿主在 blocks 里保留 argsRaw），
 * 卡的身份是那次调用的 callId；扩展页之后经 bridge kind=card 回写的
 * 标题/说明落在宿主账本，App 用 GET /extension/cards?sessionId 拉回覆盖显示。
 * 数据里没有按钮数组：唯一的动作是打开声明它的扩展（与 bridge action 口径一致，
 * 写动作不透传）。安卓 ChatScreen 尚未渲染此类卡、bridge card 只弹 toast 标题。
 */
interface ExtCardState {
  cardId: string;
  extension: string;
  title: string;
  detail: string;
  updatedAt: number;
}

interface ExtCardView {
  key: string;
  cardId: string;
  extension: string;
  title: string;
  detail: string;
  updated: boolean;
}

function subagentLine(s: SubagentEntry): string {
  if (s.kind !== 'child') {
    return s.reason === 'corrupt' ? T('record_corrupted') : (s.reason === 'unsupported' ? T('unsupported') : T('unavailable'));
  }
  const mode: string = s.mode === 'continuable' ? T('can_continue') : (s.mode === 'one-shot' ? T('one_off') :
    (s.mode === 'external' ? T('external') : T('mode_unknown')));
  return `${s.activity === 'running' ? T('running') : T('idle')} · ${mode}`;
}

const CONN_CONNECTING: string = 'connecting';
const CONN_LIVE: string = 'live';
const CONN_RECONNECTING: string = 'reconnecting';

const PAGE_LIMIT: number = 50;
const POLL_MS: number = 5000;
const WATCHDOG_MS: number = 10000;
const STALE_MS: number = 45000;
const MAX_ATTACHMENTS: number = 6;

@Entry
@Component
struct ChatPage {
  @State messages: ChatMessage[] = [];
  @State inputText: string = '';
  @State sending: boolean = false;
  @State streamingText: string = '';
  @State running: boolean = false;
  /** 运行中发送模式：'queue' 排队（默认）| 'steer' 插话。发出 / 本轮结束即复位回 queue。 */
  @State sendMode: string = 'queue';
  @State stopping: boolean = false;
  @State connState: string = CONN_CONNECTING;
  @State errorText: string = '';
  @State title: string = '';
  @State liveSteps: TurnStep[] = [];
  @State loadingOlder: boolean = false;
  @State hasMore: boolean = false;
  @State showJumpToBottom: boolean = false;
  // 交互卡
  @State approvals: ApprovalRequest[] = [];
  @State questions: QuestionRequest[] = [];
  @State interactionBusy: boolean = false;
  @State interactionError: string = '';
  // 附件 / 模型
  @State attachments: OutgoingImage[] = [];
  @State attaching: boolean = false;
  @State models: ModelsInfo | null = null;
  @State pendingSel: ModelSelection | null = null;
  @State showModelSheet: boolean = false;
  // 过程详情
  @State showStepSheet: boolean = false;
  @State stepDetail: StepDetail = { kind: 'tool' };
  @State stepLoading: boolean = false;
  @State stepError: string = '';
  // 更多
  @State showMoreSheet: boolean = false;
  @State renameText: string = '';
  @State subagents: SubagentEntry[] = [];
  // 图片灯箱
  @State lightboxUri: string = '';
  // 1.0.6：排队消息（session/queue 帧）与行标记
  @State queue: QueueItem[] = [];
  /** 'clientMessageId|steer' / 'clientMessageId|queue'：宿主行上显示「已插话 / 已排队」。本轮结束清空。 */
  @State marks: string[] = [];
  @State showQueueEdit: boolean = false;
  @State queueEditId: string = '';
  @State queueEditText: string = '';
  @State queueBusy: boolean = false;
  // 1.0.6：本轮结束摘要
  @State summary: RunSummary | null = null;
  @State summaryLoading: boolean = false;
  @State summaryOpen: boolean = false;
  @State showDiffSheet: boolean = false;
  @State diffFile: TurnFileChange = { path: '' };
  // 1.0.6：语音输入
  @State voiceOn: boolean = false;
  @State voiceStatus: string = '';
  // 1.0.6：旁问 / 团队模式 / Forge·工作树（同一个浮层，按 extraMode 切）
  @State showExtraSheet: boolean = false;
  @State extraMode: string = '';
  @State sideText: string = '';
  @State sideBusy: boolean = false;
  @State sideAnswer: string = '';
  @State sideNote: string = '';
  @State teamState: string = '';
  @State teamAvailable: string = '';
  @State teamBusy: boolean = false;
  @State teamNote: string = '';
  @State forgeText: string = '';
  @State forgeNote: string = '';
  @State forgeLoading: boolean = false;
  // 1.0.9：扩展卡片状态回写（GET /extension/cards，cardId → 最新标题/说明）
  @State extCardStates: ExtCardState[] = [];

  private sessionId: string = '';
  /** 本页会话所属宿主 instanceId：消息缓存/阅读位置按它隔离。 */
  private hostId: string = '';
  private client: ApiClient | null = null;
  private lastSeq: number = 0;
  private streamSeq: number = 0;
  private stream: SseConnection | null = null;
  private streamGen: number = 0;
  private reconnectAttempt: number = 0;
  private reconnectTimer: number = -1;
  private pollTimer: number = -1;
  private watchdogTimer: number = -1;
  private saveTimer: number = -1;
  private pullTimer: number = -1;
  private lastFrameAt: number = 0;
  private liveKeys: string[] = [];
  private followTail: boolean = true;
  private firstVisible: number = 0;
  private visible: boolean = false;
  private pendingImages: Map<string, OutgoingImage[]> = new Map<string, OutgoingImage[]>();
  private scroller: ListScroller = new ListScroller();
  private voice: VoiceSession | null = null;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  /* ── 生命周期 ─────────────────────────────────────────────────────── */

  async aboutToAppear(): Promise<void> {
    const params = router.getParams() as ChatRouteParams;
    this.sessionId = params.sessionId;
    this.title = params.title ? params.title : T('session');
    this.running = params.running === true;
    const ctx = this.ctx();
    const session: HostSession | null = await loadHostSession(ctx);
    if (!session) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    this.hostId = session.instanceId;
    const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, T('device_name_harmonyos_phone'));
    const client: ApiClient = new ApiClient(ctx, session, identity, (s: HostSession) => {
      void saveHostSession(ctx, s);
    });
    this.client = client;
    const sid: string = this.sessionId;
    setAttachmentFetcher((sessionId: string, attachmentId: string): Promise<AttachmentData> => {
      return client.getAttachment(sessionId, attachmentId);
    });
    // 1) 缓存秒开
    const cached: CachedChat | null = loadChat(ctx, session.instanceId, sid);
    if (cached !== null && cached.items.length > 0) {
      this.messages = cached.items;
      this.lastSeq = cached.lastSeq;
      this.restoreScroll();
      // 2) 增量补齐
      await this.pullIncremental();
    } else {
      await this.reloadFull();
      this.restoreScroll();
    }
    void client.markRead(sid).catch(() => {
      // 标记已读失败不挡聊天
    });
    void this.loadModels();
    void this.loadSubagents();
    void this.loadExtCards();
    this.refreshSummaryTurn(false);
    this.visible = true;
    AppStorage.setOrCreate<string>(KEY_OPEN_SESSION, this.sessionId);
    this.openStream();
    this.startWatchdog();
  }

  onPageShow(): void {
    if (!this.client) {
      return;
    }
    this.visible = true;
    AppStorage.setOrCreate<string>(KEY_OPEN_SESSION, this.sessionId);
    void this.loadSubagents(); // 从子代理页回来时活动状态可能变了
    void this.loadExtCards(); // 从扩展页回来时卡状态可能已被回写
    // 从后台/别的页回来：流不在就立刻重连，并补一次增量
    if (this.stream === null) {
      this.reconnectAttempt = 0;
      this.openStream();
      void this.pullIncremental();
    }
    this.startWatchdog();
  }

  onPageHide(): void {
    this.visible = false;
    AppStorage.setOrCreate<string>(KEY_OPEN_SESSION, '');
    this.stopVoice();
    this.rememberScroll();
    this.persistNow();
    // 离开前台就收掉长连接，回来再续（省电；断线续传靠 lastSeq）
    this.closeStream();
    this.stopPolling();
    this.stopWatchdog();
    this.clearReconnect();
  }

  aboutToDisappear(): void {
    AppStorage.setOrCreate<string>(KEY_OPEN_SESSION, '');
    this.stopVoice();
    this.rememberScroll();
    this.persistNow();
    this.closeStream();
    this.stopPolling();
    this.stopWatchdog();
    this.clearReconnect();
    if (this.saveTimer >= 0) {
      clearTimeout(this.saveTimer);
      this.saveTimer = -1;
    }
    if (this.pullTimer >= 0) {
      clearTimeout(this.pullTimer);
      this.pullTimer = -1;
    }
    setAttachmentFetcher(null);
  }

  /** 系统返回：先关最上层的浮层，再退页面。 */
  onBackPress(): boolean {
    if (this.lightboxUri) {
      this.lightboxUri = '';
      return true;
    }
    if (this.showStepSheet || this.showModelSheet || this.showMoreSheet || this.showQueueEdit ||
      this.showDiffSheet || this.showExtraSheet) {
      this.showStepSheet = false;
      this.showModelSheet = false;
      this.showMoreSheet = false;
      this.showQueueEdit = false;
      this.showDiffSheet = false;
      this.showExtraSheet = false;
      return true;
    }
    return false;
  }

  /* ── 滚动：跟尾、恢复、翻页 ─────────────────────────────────────── */

  private tailIndex(): number {
    return this.messages.length; // 尾部固定一个 ListItem（流式气泡/过程/占位）
  }

  private scrollToEnd(animate: boolean): void {
    this.scroller.scrollToIndex(this.tailIndex(), animate, ScrollAlign.END);
  }

  private onNewContent(): void {
    if (this.followTail) {
      setTimeout(() => {
        this.scrollToEnd(false);
      }, 0);
    } else {
      this.showJumpToBottom = true;
    }
  }

  private rememberScroll(): void {
    if (!this.sessionId) {
      return;
    }
    const idx: number = Math.min(this.firstVisible, Math.max(0, this.messages.length - 1));
    const memo: ScrollMemo = {
      index: idx,
      atBottom: this.followTail,
      anchorId: this.messages.length > 0 ? this.messages[idx].id : ''
    };
    setScrollMemo(this.hostId, this.sessionId, memo);
  }

  private restoreScroll(): void {
    const memo: ScrollMemo | null = getScrollMemo(this.hostId, this.sessionId);
    setTimeout(() => {
      if (memo === null || memo.atBottom) {
        this.followTail = true;
        this.scrollToEnd(false);
        return;
      }
      let idx: number = memo.index;
      for (let i = 0; i < this.messages.length; i++) {
        if (this.messages[i].id === memo.anchorId) {
          idx = i;
          break;
        }
      }
      this.followTail = false;
      this.scroller.scrollToIndex(Math.min(idx, this.tailIndex()), false, ScrollAlign.START);
    }, 50);
  }

  private firstSeq(): number {
    let min: number = -1;
    for (const m of this.messages) {
      if (typeof m.seq === 'number' && m.seq > 0 && (min < 0 || m.seq < min)) {
        min = m.seq;
      }
    }
    return min;
  }

  async loadOlder(): Promise<void> {
    if (!this.client || this.loadingOlder || !this.hasMore) {
      return;
    }
    const before: number = this.firstSeq();
    if (before <= 0) {
      return;
    }
    this.loadingOlder = true;
    try {
      const result: MessagesResult = await this.client.getMessages(this.sessionId,
        { beforeSeq: before, limit: PAGE_LIMIT } as GetMessagesOpts);
      const known: Set<string> = new Set<string>();
      for (const m of this.messages) {
        known.add(m.id);
      }
      const older: ChatMessage[] = result.items.filter((m: ChatMessage) => !known.has(m.id));
      this.hasMore = result.hasMore;
      if (older.length > 0) {
        const anchor: number = this.firstVisible;
        this.messages = older.concat(this.messages);
        // 以原来第一条可见的正文为锚点：补页后它的下标后移了 older.length
        setTimeout(() => {
          this.scroller.scrollToIndex(anchor + older.length, false, ScrollAlign.START);
        }, 0);
      }
    } catch (e) {
      this.handleError(e as Object, false);
    } finally {
      this.loadingOlder = false;
    }
  }

  /* ── 数据：全量 / 增量 / 合并 / 缓存 ─────────────────────────────── */

  private keyOf(m: ChatMessage): string {
    const steps: number = m.turnProcess ? m.turnProcess.steps.length : 0;
    const text: number = messageText(m).length;
    const imgs: number = m.images ? m.images.length : 0;
    const files: number = m.presentedFiles ? m.presentedFiles.length : 0;
    // 含扩展卡片的行把回写状态签进 key，卡标题/说明被回写后这一行才会重画
    let extSig: string = '';
    if (m.blocks && m.blocks.some((b: ContentBlock) => b.name === 'extension_present')) {
      let upd: number = 0;
      for (const s of this.extCardStates) {
        upd += s.updatedAt;
      }
      extSig = `|ext${this.extCardStates.length}:${upd}`;
    }
    return `${m.id}|${m.seq ? m.seq : 0}|${text}|${steps}|${imgs}|${files}|${m.localState ? m.localState : ''}|${m.localMode ? m.localMode : ''}|${m.status ? m.status : ''}|${this.markerOf(m)}${extSig}`;
  }

  /** 把一批消息并进列表：同 id 覆盖（过程清单等会在原行上更新），新 id 追加；对上 clientMessageId 的乐观行被替换。 */
  private mergeMessages(incoming: ChatMessage[]): boolean {
    if (incoming.length === 0) {
      return false;
    }
    const list: ChatMessage[] = this.messages.slice(0);
    const byId: Map<string, number> = new Map<string, number>();
    const byClientId: Map<string, number> = new Map<string, number>();
    for (let i = 0; i < list.length; i++) {
      byId.set(list[i].id, i);
      const cm: string | undefined = list[i].clientMessageId;
      if (cm && list[i].localState !== undefined) {
        byClientId.set(cm, i);
      }
    }
    let appended: boolean = false;
    const drop: Set<number> = new Set<number>();
    for (const m of incoming) {
      const at: number | undefined = byId.get(m.id);
      if (at !== undefined) {
        list[at] = m;
        continue;
      }
      if (m.clientMessageId) {
        const local: number | undefined = byClientId.get(m.clientMessageId);
        if (local !== undefined) {
          drop.add(local);
          this.pendingImages.delete(m.clientMessageId);
        }
      }
      list.push(m);
      byId.set(m.id, list.length - 1);
      appended = true;
    }
    let next: ChatMessage[] = list;
    if (drop.size > 0) {
      next = list.filter((m: ChatMessage, i: number) => !drop.has(i));
    }
    // 本地乐观行始终留在末尾（宿主行到达前）
    const locals: ChatMessage[] = next.filter((m: ChatMessage) => m.localState !== undefined);
    if (locals.length > 0) {
      next = next.filter((m: ChatMessage) => m.localState === undefined).concat(locals);
    }
    this.messages = next;
    this.schedulePersist();
    return appended;
  }

  private schedulePersist(): void {
    if (this.saveTimer >= 0) {
      return;
    }
    this.saveTimer = setTimeout(() => {
      this.saveTimer = -1;
      this.persistNow();
    }, 1500);
  }

  private persistNow(): void {
    if (this.sessionId && this.messages.length > 0) {
      saveChat(this.ctx(), this.hostId, this.sessionId, this.messages, this.lastSeq);
    }
  }

  async reloadFull(): Promise<void> {
    if (!this.client) {
      return;
    }
    try {
      const result: MessagesResult = await this.client.getMessages(this.sessionId, { limit: PAGE_LIMIT } as GetMessagesOpts);
      const locals: ChatMessage[] = this.messages.filter((m: ChatMessage) => m.localState !== undefined);
      this.messages = result.items.concat(locals);
      this.lastSeq = result.lastSeq;
      this.hasMore = result.hasMore;
      this.errorText = '';
      this.schedulePersist();
      this.onNewContent();
    } catch (e) {
      this.handleError(e as Object, true);
    }
  }

  /** 尾窗刷新：一轮结束后开启这一轮的那条消息上的过程清单会更新，但增量只给新 seq，所以整窗对齐一次。 */
  async refreshTail(): Promise<void> {
    if (!this.client) {
      return;
    }
    try {
      const result: MessagesResult = await this.client.getMessages(this.sessionId, { limit: PAGE_LIMIT } as GetMessagesOpts);
      const appended: boolean = this.mergeMessages(result.items);
      this.lastSeq = Math.max(this.lastSeq, result.lastSeq);
      if (appended) {
        this.onNewContent();
      }
    } catch (e) {
      this.handleError(e as Object, false);
    }
  }

  async pullIncremental(): Promise<void> {
    if (!this.client) {
      return;
    }
    try {
      const result: MessagesResult = await this.client.getMessages(this.sessionId,
        { afterSeq: this.lastSeq, limit: 100 } as GetMessagesOpts);
      if (result.resyncRequired) {
        await this.reloadFull();
        return;
      }
      this.errorText = '';
      if (result.items.length > 0) {
        const appended: boolean = this.mergeMessages(result.items);
        if (appended) {
          this.onNewContent();
        }
      }
      this.lastSeq = Math.max(this.lastSeq, result.lastSeq);
    } catch (e) {
      this.handleError(e as Object, false);
    }
  }

  /** 多个事件帧挤在一起时合并成一次增量拉取。 */
  private schedulePull(): void {
    if (this.pullTimer >= 0) {
      return;
    }
    this.pullTimer = setTimeout(() => {
      this.pullTimer = -1;
      void this.pullIncremental();
    }, 300);
  }

  private handleError(e: Object, show: boolean): void {
    if (e instanceof ApiError) {
      if (e.httpStatus === 401) {
        // 凭据吊销/过期：宿主明确说不要盲目重连，回配对页重扫码
        router.replaceUrl({ url: 'pages/PairPage' });
        return;
      }
      if (show) {
        this.errorText = e.userText();
      }
    } else if (show) {
      this.errorText = T('couldn_t_fetch_messages') + (e as Error).message;
    }
  }

  /* ── 实时流：连接、重连、轮询兜底、看门狗 ─────────────────────────── */

  private openStream(): void {
    if (!this.client) {
      return;
    }
    this.closeStream();
    this.streamGen += 1;
    const gen: number = this.streamGen;
    this.connState = this.reconnectAttempt > 0 ? CONN_RECONNECTING : CONN_CONNECTING;
    this.lastFrameAt = Date.now();
    const resumeSeq: number = Math.max(this.lastSeq, this.streamSeq);
    void this.client.openSessionStream(this.sessionId, resumeSeq, {
      onPayload: (payload: Record<string, Object>) => {
        if (gen !== this.streamGen) {
          return; // 旧连接迟到的帧
        }
        this.onStreamAlive();
        void this.handlePayload(payload);
      },
      onError: (message: string) => {
        if (gen === this.streamGen) {
          this.onStreamDown();
        }
      },
      onClose: () => {
        if (gen === this.streamGen) {
          this.onStreamDown();
        }
      }
    }).then((conn: SseConnection) => {
      if (gen !== this.streamGen) {
        conn.close();
        return;
      }
      this.stream = conn;
    }).catch(() => {
      if (gen === this.streamGen) {
        this.onStreamDown();
      }
    });
  }

  private onStreamAlive(): void {
    this.lastFrameAt = Date.now();
    if (this.connState !== CONN_LIVE) {
      const wasDown: boolean = this.connState === CONN_RECONNECTING;
      this.connState = CONN_LIVE;
      this.reconnectAttempt = 0;
      this.stopPolling();
      if (wasDown) {
        // 断线期间可能漏了东西：补一次增量（流本身也会按 lastSeq 回放）
        this.schedulePull();
      }
    }
  }

  private onStreamDown(): void {
    this.closeStream();
    if (!this.visible) {
      return;
    }
    this.connState = CONN_RECONNECTING;
    this.startPolling();
    this.scheduleReconnect();
  }

  private scheduleReconnect(): void {
    if (this.reconnectTimer >= 0) {
      return;
    }
    const base: number = Math.min(30000, 1000 * Math.pow(2, Math.min(this.reconnectAttempt, 5)));
    const delay: number = Math.round(base * (0.7 + Math.random() * 0.6));
    this.reconnectAttempt += 1;
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = -1;
      if (this.visible) {
        this.openStream();
      }
    }, delay);
  }

  private clearReconnect(): void {
    if (this.reconnectTimer >= 0) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
    }
  }

  private closeStream(): void {
    if (this.stream) {
      this.stream.close();
      this.stream = null;
    }
  }

  private startPolling(): void {
    if (this.pollTimer >= 0) {
      return;
    }
    this.pollTimer = setInterval(() => {
      void this.pullIncremental();
    }, POLL_MS);
  }

  private stopPolling(): void {
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private startWatchdog(): void {
    if (this.watchdogTimer >= 0) {
      return;
    }
    this.watchdogTimer = setInterval(() => {
      // 宿主每 15 秒发一帧心跳；连续 45 秒什么都没收到就当这条流死了
      if (this.connState === CONN_LIVE && Date.now() - this.lastFrameAt > STALE_MS) {
        this.onStreamDown();
      }
    }, WATCHDOG_MS);
  }

  private stopWatchdog(): void {
    if (this.watchdogTimer >= 0) {
      clearInterval(this.watchdogTimer);
      this.watchdogTimer = -1;
    }
  }

  private async handlePayload(payload: Record<string, Object>): Promise<void> {
    const type: string = frameType(payload);
    const seq: number = seqOf(payload);
    if (seq > this.streamSeq) {
      this.streamSeq = seq;
    }
    if (type === 'session/heartbeat') {
      return;
    }
    if (type === 'assistant/chunk') {
      const text: string = chunkText(payload);
      if (text) {
        this.running = true;
        this.streamingText += text;
        this.onNewContent();
      }
      return;
    }
    if (type === 'session/live-steps') {
      const frame: LiveStepsFrame = parseLiveSteps(payload);
      const merged: LiveStepsFrame = mergeLiveSteps(this.liveSteps, this.liveKeys, frame);
      this.liveSteps = merged.steps;
      this.liveKeys = merged.keys;
      if (merged.steps.length > 0) {
        this.running = true;
        this.onNewContent();
      }
      return;
    }
    if (type === 'approval/requested') {
      const parsed: ApprovalRequest | null = parseApproval(payload);
      if (parsed === null) {
        return;
      }
      const card: ApprovalRequest = parsed;
      const exists: boolean = this.approvals.some((x: ApprovalRequest) => x.approvalId === card.approvalId);
      if (!exists) {
        this.approvals = this.approvals.concat([card]);
        this.interactionError = '';
      } else {
        // 同一张卡的内容升级帧（占位 → 宿主真 id 补全事实行等）：按 approvalId 覆盖
        this.approvals = this.approvals.map((x: ApprovalRequest) => x.approvalId === card.approvalId ? card : x);
      }
      return;
    }
    if (type === 'approval/resolved') {
      const id: string = typeof payload['approvalId'] === 'string' ? payload['approvalId'] as string : '';
      this.approvals = this.approvals.filter((x: ApprovalRequest) => x.approvalId !== id);
      this.interactionError = '';
      return;
    }
    if (type === 'question/requested') {
      const parsedQ: QuestionRequest | null = parseQuestion(payload);
      if (parsedQ === null) {
        return;
      }
      const qcard: QuestionRequest = parsedQ;
      if (!this.questions.some((x: QuestionRequest) => x.rpcId === qcard.rpcId)) {
        this.questions = this.questions.concat([qcard]);
        this.interactionError = '';
      }
      return;
    }
    if (type === 'question/resolved') {
      const id: string = typeof payload['questionRpcId'] === 'string' ? payload['questionRpcId'] as string : '';
      this.questions = this.questions.filter((x: QuestionRequest) => x.rpcId !== id);
      this.interactionError = '';
      return;
    }
    if (type === 'session/question-reply') {
      const item: ChatMessage | null = parseQuestionReply(payload);
      if (item !== null && this.mergeMessages([item])) {
        this.onNewContent();
      }
      return;
    }
    if (type === 'turn/start') {
      this.running = true;
      this.liveSteps = [];
      this.liveKeys = [];
      this.schedulePull();
      return;
    }
    if (type === 'turn/end') {
      this.running = false;
      this.sendMode = 'queue';
      this.stopping = false;
      this.streamingText = '';
      this.liveSteps = [];
      this.liveKeys = [];
      this.marks = [];
      await this.refreshTail();
      this.refreshSummaryTurn(true);
      if (this.client && this.visible) {
        void this.client.markRead(this.sessionId).catch(() => {
        });
      }
      return;
    }
    if (type === 'assistant/message') {
      // 一步的回复定稿：草稿气泡收掉，以消息接口为准
      this.streamingText = '';
      this.schedulePull();
      return;
    }
    if (type === 'session/resync-required') {
      await this.pullIncremental();
      return;
    }
    if (type === 'session/queue') {
      this.onQueueFrame(payload);
      return;
    }
    if (type === 'session/turn-facts' || type === 'session/workflow-runs' ||
      type === 'session/jobs' || type === 'session/event') {
      return;
    }
    // 其余带 seq 的会话事件（user/message、tool/result、compaction…）：合并拉一次
    if (seq >= 0) {
      this.schedulePull();
    }
  }

  /* ── 发送 / 停止 / 附件 / 模型 ─────────────────────────────────── */

  async send(): Promise<void> {
    const text: string = this.inputText.trim();
    if ((!text && this.attachments.length === 0) || !this.client || this.sending) {
      return;
    }
    const clientMessageId: string = b64urlEncode(randomBytes(12));
    const images: OutgoingImage[] = this.attachments.slice(0);
    const shown: MessageImage[] = [];
    for (const img of images) {
      const mi: MessageImage = { mediaType: img.mediaType, data: img.data, name: img.name };
      shown.push(mi);
    }
    // 模式只在运行中才有区别：非运行中一律原发送（queue），不带插话标记。
    const wasRunning: boolean = this.running;
    const mode: string = wasRunning && this.sendMode === 'steer' ? 'steer' : 'queue';
    const optimistic: ChatMessage = {
      id: 'local-' + clientMessageId,
      role: 'user',
      text: text,
      clientMessageId: clientMessageId,
      time: Date.now(),
      images: shown.length > 0 ? shown : undefined,
      localState: 'sending',
      localMode: wasRunning ? mode : undefined
    };
    this.pendingImages.set(clientMessageId, images);
    this.messages = this.messages.concat([optimistic]);
    this.inputText = '';
    this.attachments = [];
    this.sendMode = 'queue'; // 发出即复位，下一条不会误带插话
    this.followTail = true;
    this.onNewContent();
    await this.deliver(optimistic, text, images, mode, wasRunning);
  }

  /** 真正发出（首次与重试共用同一个 clientMessageId 与同一个 mode）。 */
  private async deliver(local: ChatMessage, text: string, images: OutgoingImage[], mode: string,
    wasRunning: boolean): Promise<void> {
    if (!this.client) {
      return;
    }
    this.sending = true;
    const cmId: string = local.clientMessageId ? local.clientMessageId : '';
    try {
      await this.client.sendContent(this.sessionId, text, images, cmId, mode, this.pendingSel);
      this.pendingSel = null;
      this.running = true;
      this.setLocalState(cmId, 'sent');
      if (wasRunning && cmId) {
        this.addMark(cmId, mode === 'steer' ? 'steer' : 'queue');
      }
      if (wasRunning) {
        promptAction.showToast({
          message: mode === 'steer' ? T('steered_injected_into_the_current') : T('queued_sends_after_this_turn_ends')
        });
      }
      await this.pullIncremental();
      void this.loadModels();
    } catch (e) {
      this.setLocalState(cmId, 'failed');
      promptAction.showToast({
        message: e instanceof ApiError ? e.userText() : (T('send_failed_2') + (e as Error).message)
      });
    } finally {
      this.sending = false;
    }
  }

  private setLocalState(clientMessageId: string, state: string): void {
    this.messages = this.messages.map((m: ChatMessage) => {
      if (m.localState !== undefined && m.clientMessageId === clientMessageId) {
        const copy: ChatMessage = {
          id: m.id,
          role: m.role,
          text: m.text,
          images: m.images,
          clientMessageId: m.clientMessageId,
          time: m.time,
          localState: state,
          localMode: m.localMode
        };
        return copy;
      }
      return m;
    });
  }

  async retry(m: ChatMessage): Promise<void> {
    const cmId: string = m.clientMessageId ? m.clientMessageId : '';
    const images: OutgoingImage[] | undefined = this.pendingImages.get(cmId);
    this.setLocalState(cmId, 'sending');
    // 重试沿用当初的模式；但本轮已经结束时插话无从打断，按普通发送走。
    const mode: string = this.running && m.localMode === 'steer' ? 'steer' : 'queue';
    await this.deliver(m, m.text ? m.text : '', images !== undefined ? images : [], mode, this.running);
  }

  async stop(): Promise<void> {
    if (!this.client || this.stopping) {
      return;
    }
    this.stopping = true;
    try {
      // 停止请求受理 ≠ 已经停下：等 turn/end 帧再收运行态
      await this.client.stopSession(this.sessionId);
    } catch (e) {
      this.stopping = false;
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('stop_failed') });
    }
  }

  async pickImages(): Promise<void> {
    if (this.attaching) {
      return;
    }
    const room: number = MAX_ATTACHMENTS - this.attachments.length;
    if (room <= 0) {
      promptAction.showToast({ message: TF('at_most_images_at_a_time', MAX_ATTACHMENTS) });
      return;
    }
    try {
      const uris: string[] = await pickImageUris(room);
      if (uris.length === 0) {
        return;
      }
      this.attaching = true;
      for (const uri of uris) {
        try {
          const img: OutgoingImage = await loadImageForSend(uri);
          this.attachments = this.attachments.concat([img]);
        } catch (e) {
          promptAction.showToast({ message: T('one_image_couldn_t_be_read_and_was') });
        }
      }
    } catch (e) {
      promptAction.showToast({ message: T('couldn_t_open_the_gallery') + (e as Error).message });
    } finally {
      this.attaching = false;
    }
  }

  private removeAttachment(id: string): void {
    this.attachments = this.attachments.filter((a: OutgoingImage) => a.id !== id);
  }

  private keyedAttachments(): KeyedAttachment[] {
    const out: KeyedAttachment[] = [];
    for (const a of this.attachments) {
      const k: KeyedAttachment = { image: a, key: a.id };
      out.push(k);
    }
    return out;
  }

  async loadModels(): Promise<void> {
    if (!this.client) {
      return;
    }
    try {
      this.models = await this.client.getModels(this.sessionId);
    } catch (e) {
      // 旧宿主没有模型目录：不显示选择入口
      this.models = null;
    }
  }

  async loadSubagents(): Promise<void> {
    if (!this.client) {
      return;
    }
    try {
      this.subagents = await this.client.getSubagents(this.sessionId);
    } catch (e) {
      this.subagents = [];
    }
  }

  private currentSelection(): ModelSelection | null {
    if (this.pendingSel !== null) {
      return this.pendingSel;
    }
    if (this.models !== null && this.models.current) {
      return this.models.current;
    }
    return null;
  }

  private modelLabel(): string {
    const sel: ModelSelection | null = this.currentSelection();
    if (sel === null || this.models === null) {
      return '';
    }
    let name: string = sel.model;
    for (const g of this.models.groups) {
      if (g.id === sel.provider) {
        for (const m of g.models) {
          if (m.id === sel.model) {
            name = m.name;
          }
        }
      }
    }
    return sel.reasoningEffort ? `${name} · ${sel.reasoningEffort}` : name;
  }

  private modelRows(): ModelRow[] {
    const out: ModelRow[] = [];
    if (this.models === null) {
      return out;
    }
    for (const g of this.models.groups) {
      for (const m of g.models) {
        const r: ModelRow = { group: g, model: m, key: `${g.id}/${m.id}` };
        out.push(r);
      }
    }
    return out;
  }

  private isSelected(row: ModelRow): boolean {
    const sel: ModelSelection | null = this.currentSelection();
    return sel !== null && sel.provider === row.group.id && sel.model === row.model.id;
  }

  private effortsOf(row: ModelRow): ModelEffort[] {
    return row.model.reasoning ? row.model.reasoning.efforts : [];
  }

  private choose(row: ModelRow, effort: string): void {
    const sel: ModelSelection = { provider: row.group.id, model: row.model.id };
    if (effort) {
      sel.reasoningEffort = effort;
    } else if (row.model.reasoning && row.model.reasoning.defaultEffort) {
      sel.reasoningEffort = row.model.reasoning.defaultEffort;
    }
    this.pendingSel = sel;
    this.showModelSheet = false;
    promptAction.showToast({ message: T('selected_takes_effect_with_the_next') });
  }

  /* ── 1.0.6：排队消息（session/queue 帧 + /session/queue/update） ─────── */

  private markerOf(m: ChatMessage): string {
    const cm: string = m.clientMessageId ? m.clientMessageId : '';
    if (!cm || m.role !== 'user') {
      return '';
    }
    if (this.marks.indexOf(cm + '|steer') >= 0) {
      return 'steer';
    }
    if (this.marks.indexOf(cm + '|queue') >= 0) {
      return 'queue';
    }
    return '';
  }

  private addMark(cm: string, mode: string): void {
    const kept: string[] = this.marks.filter((k: string) => !k.startsWith(cm + '|'));
    kept.push(cm + '|' + mode);
    this.marks = kept;
  }

  private onQueueFrame(payload: Record<string, Object>): void {
    const items: QueueItem[] = parseQueueFrame(payload);
    this.queue = items.filter((q: QueueItem) => q.placement === 'queued');
    // 宿主回执「已经收下插话」（placement=steering）：按正文把对应的本机发出行标成已插话
    const steering: string[] = items.filter((q: QueueItem) => q.placement === 'steering').map((q: QueueItem) => q.text);
    if (steering.length === 0) {
      return;
    }
    for (const m of this.messages) {
      if (m.role === 'user' && m.clientMessageId && steering.indexOf(messageText(m)) >= 0) {
        this.addMark(m.clientMessageId, 'steer');
      }
    }
  }

  private openQueueEdit(q: QueueItem): void {
    this.queueEditId = q.id;
    this.queueEditText = q.text;
    this.showQueueEdit = true;
  }

  async queueAct(q: QueueItem, kind: string, text: string): Promise<void> {
    if (!this.client || this.queueBusy) {
      return;
    }
    this.queueBusy = true;
    try {
      await this.client.queueUpdate(this.sessionId, q.id, kind, text);
      if (kind === 'edit') {
        this.queue = this.queue.map((x: QueueItem) => {
          if (x.id !== q.id) {
            return x;
          }
          const n: QueueItem = { id: x.id, placement: x.placement, text: text };
          return n;
        });
        promptAction.showToast({ message: T('updated') });
      } else {
        this.queue = this.queue.filter((x: QueueItem) => x.id !== q.id);
        promptAction.showToast({ message: kind === 'steer' ? T('changed_to_steer') : T('withdrawn') });
      }
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : (T('operation_failed_2') + (e as Error).message) });
    } finally {
      this.queueBusy = false;
    }
  }

  async confirmQueueRemove(q: QueueItem): Promise<void> {
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: T('withdraw_queued_message'),
        message: T('this_message_hasn_t_been_sent_to_the'),
        buttons: [
          { text: T('cancel'), color: '#7A7D83' },
          { text: T('withdraw'), color: '#B3261E' }
        ]
      });
      if (res.index === 1) {
        await this.queueAct(q, 'remove', '');
      }
    } catch (e) {
      // 关掉对话框
    }
  }

  private saveQueueEdit(): void {
    const t: string = this.queueEditText.trim();
    const item: QueueItem | undefined = this.queue.find((x: QueueItem) => x.id === this.queueEditId);
    this.showQueueEdit = false;
    if (t && item !== undefined) {
      void this.queueAct(item, 'edit', t);
    }
  }

  /* ── 1.0.6：本轮结束摘要（stop-summary + changes + artifacts） ─────────── */

  private refreshSummaryTurn(autoLoad: boolean): void {
    const lt: LastTurn | null = lastTurnOf(this.messages);
    if (lt === null) {
      return;
    }
    const cur: RunSummary | null = this.summary;
    if (cur === null || cur.turn !== lt.turn) {
      const fresh: RunSummary = {
        turn: lt.turn,
        fileCounts: lt.fileCounts,
        outcome: normalizeOutcome(lt.outcome),
        loaded: false,
        stop: null,
        changes: [],
        changesTruncated: false,
        changesError: '',
        artifacts: []
      };
      this.summary = fresh;
      this.summaryOpen = false;
    }
    if (autoLoad) {
      void this.loadSummary();
    }
  }

  async loadSummary(): Promise<void> {
    const s0: RunSummary | null = this.summary;
    if (s0 === null || !this.client || this.summaryLoading) {
      return;
    }
    const client: ApiClient = this.client;
    this.summaryLoading = true;
    try {
      const stopP: Promise<Record<string, Object>> = client.getStopSummary(this.sessionId, s0.turn);
      const chP: Promise<Record<string, Object>> = client.getSessionChanges(this.sessionId, s0.turn);
      let stop: StopSummary | null = null;
      try {
        stop = parseStopSummary(await stopP);
      } catch (e) {
        stop = null;
      }
      let changes: TurnFileChange[] = [];
      let truncated: boolean = false;
      let err: string = '';
      try {
        const ch: Record<string, Object> = await chP;
        changes = parseChanges(ch);
        truncated = ch['truncated'] === true;
      } catch (e) {
        err = e instanceof ApiError ? e.userText() : (e as Error).message;
      }
      const paths: string[] = summaryPaths(changes, s0.fileCounts);
      let arts: ArtifactState[] = [];
      if (paths.length > 0) {
        try {
          arts = parseArtifacts(await client.getArtifacts(this.sessionId, paths));
        } catch (e) {
          arts = [];
        }
      }
      const now: RunSummary | null = this.summary;
      if (now === null || now.turn !== s0.turn) {
        return;
      }
      const done: RunSummary = {
        turn: s0.turn,
        fileCounts: s0.fileCounts,
        outcome: s0.outcome,
        loaded: true,
        stop: stop,
        changes: changes,
        changesTruncated: truncated,
        changesError: err,
        artifacts: arts
      };
      this.summary = done;
      this.summaryOpen = true;
    } finally {
      this.summaryLoading = false;
    }
  }

  private summaryFiles(): TurnFileChange[] {
    const s: RunSummary | null = this.summary;
    if (s === null) {
      return [];
    }
    return s.changes.length > 0 ? s.changes : s.fileCounts;
  }

  private summaryVisible(): boolean {
    const s: RunSummary | null = this.summary;
    if (s === null || this.running) {
      return false;
    }
    const files: TurnFileChange[] = this.summaryFiles();
    if (s.loaded) {
      return !stopSummaryEmpty(s.stop) || files.length > 0 || s.artifacts.length > 0;
    }
    // 没加载前：只有这一轮改过文件或非正常结束时才摆出折叠卡，免得每条会话都多一行
    return this.summaryLoading || files.length > 0 || (s.outcome !== '' && s.outcome !== 'completed' && s.outcome !== 'running');
  }

  private outcomeLabel(o: string): string {
    if (o === 'completed') {
      return T('completed');
    }
    if (o === 'stopped') {
      return T('stopped');
    }
    if (o === 'error') {
      return T('error_2');
    }
    if (o === 'max-tokens') {
      return T('output_hit_the_limit');
    }
    if (o === 'running') {
      return T('running');
    }
    return o;
  }

  private summaryLine(): string {
    const s: RunSummary | null = this.summary;
    if (s === null) {
      return '';
    }
    const bits: string[] = [];
    const n: number = this.summaryFiles().length;
    if (n > 0) {
      bits.push(TF('changed_files_2', n));
    }
    if (s.stop !== null && s.stop.outboundCount > 0) {
      bits.push(TF('sent_out_times', s.stop.outboundCount));
    }
    if (s.outcome) {
      bits.push(this.outcomeLabel(s.outcome));
    }
    return bits.length > 0 ? bits.join(' · ') : T('tap_to_see_what_this_turn_did');
  }

  private artifactOf(path: string): ArtifactState | null {
    const s: RunSummary | null = this.summary;
    if (s === null) {
      return null;
    }
    for (const a of s.artifacts) {
      if (a.path === path) {
        return a;
      }
    }
    return null;
  }

  private countOf(path: string): TurnFileChange | null {
    const s: RunSummary | null = this.summary;
    if (s === null) {
      return null;
    }
    for (const f of s.fileCounts) {
      if (f.path === path) {
        return f;
      }
    }
    return null;
  }

  private artifactLabel(a: ArtifactState): string {
    if (a.status === 'ok') {
      return a.size !== undefined ? formatSize(a.size) : T('present');
    }
    if (a.status === 'missing') {
      return T('gone');
    }
    if (a.status === 'denied') {
      return T('no_read_permission');
    }
    return a.status;
  }

  private extraArtifacts(): ArtifactState[] {
    const s: RunSummary | null = this.summary;
    if (s === null) {
      return [];
    }
    const files: TurnFileChange[] = this.summaryFiles();
    return s.artifacts.filter((a: ArtifactState) => !files.some((f: TurnFileChange) => f.path === a.path));
  }

  private openChange(f: TurnFileChange): void {
    if (f.oldText !== undefined || f.newText !== undefined) {
      this.diffFile = f;
      this.showDiffSheet = true;
    } else {
      this.openPath(f.path);
    }
  }

  /* ── 1.0.6：语音输入 ───────────────────────────────────────────── */

  async toggleVoice(): Promise<void> {
    if (!this.client) {
      return;
    }
    if (this.voice !== null && this.voice.isActive()) {
      await this.voice.stop();
      return;
    }
    const cb: VoiceCallbacks = new VoiceCallbacks();
    cb.onText = (t: string) => {
      const cur: string = this.inputText;
      this.inputText = cur ? (cur.endsWith(' ') || cur.endsWith('\n') ? cur + t : cur + ' ' + t) : t;
    };
    cb.onStatus = (t: string) => {
      this.voiceStatus = t;
    };
    cb.onListening = (on: boolean) => {
      this.voiceOn = on;
    };
    cb.onToast = (t: string) => {
      promptAction.showToast({ message: t });
    };
    this.voice = new VoiceSession(this.ctx(), this.client, this.hostId, cb);
    const mode: string = await getSetting(this.ctx(), SETTING_VOICE_MODE, VOICE_AUTO);
    await this.voice.start(mode);
  }

  private stopVoice(): void {
    if (this.voice !== null) {
      this.voice.dispose();
      this.voice = null;
    }
    this.voiceOn = false;
    this.voiceStatus = '';
  }

  /* ── 1.0.6：旁问 / 团队模式 / Forge·工作树 ───────────────────────── */

  private openExtra(mode: string): void {
    this.showMoreSheet = false;
    this.extraMode = mode;
    this.showExtraSheet = true;
    if (mode === 'side') {
      this.sideAnswer = '';
      this.sideNote = '';
    } else if (mode === 'team') {
      void this.loadTeam();
    } else if (mode === 'forge') {
      void this.loadForge();
    }
  }

  async askSide(): Promise<void> {
    const q: string = this.sideText.trim();
    if (!q || !this.client || this.sideBusy) {
      return;
    }
    this.sideBusy = true;
    this.sideAnswer = '';
    this.sideNote = '';
    try {
      const r: Record<string, Object> = await this.client.sideQuestion(this.sessionId, q);
      const ans: Object | undefined = r['answer'];
      let text: string = typeof r['text'] === 'string' ? r['text'] as string : '';
      if (!text && typeof ans === 'string') {
        text = ans as string;
      } else if (!text && ans !== undefined && ans !== null && typeof ans === 'object') {
        const t2: Object | undefined = (ans as Record<string, Object>)['text'];
        text = typeof t2 === 'string' ? t2 as string : '';
      }
      this.sideAnswer = text ? text : T('the_computer_returned_no_text');
    } catch (e) {
      if (e instanceof ApiError && e.code === 'side-question-unsupported') {
        this.sideNote = T('the_dsh_plugin_on_the_computer_doesn');
      } else {
        this.sideNote = e instanceof ApiError ? e.userText() : (e as Error).message;
      }
    } finally {
      this.sideBusy = false;
    }
  }

  async loadTeam(): Promise<void> {
    if (!this.client) {
      return;
    }
    this.teamNote = '';
    this.teamState = '';
    this.teamAvailable = '';
    try {
      const st: Record<string, Object> = await this.client.getStatus();
      if (typeof st['teamAvailable'] === 'boolean') {
        this.teamAvailable = st['teamAvailable'] === true ? 'yes' : 'no';
      }
    } catch (e) {
      this.teamAvailable = '';
    }
    try {
      const stats: Record<string, Object> = await this.client.getSessionStats(this.sessionId);
      const proj: Object | undefined = stats['projections'];
      if (proj !== undefined && proj !== null && typeof proj === 'object') {
        const team: Object | undefined = (proj as Record<string, Object>)['agentTeam'];
        if (team !== undefined && team !== null && typeof team === 'object') {
          const en: Object | undefined = (team as Record<string, Object>)['enabled'];
          if (typeof en === 'boolean') {
            this.teamState = en === true ? 'on' : 'off';
          }
        }
      }
    } catch (e) {
      this.teamState = '';
    }
  }

  async setTeam(on: boolean): Promise<void> {
    if (!this.client || this.teamBusy) {
      return;
    }
    this.teamBusy = true;
    this.teamNote = '';
    try {
      await this.client.setTeamMode(this.sessionId, on);
      promptAction.showToast({ message: on ? T('team_mode_on') : T('team_mode_off') });
      await this.loadTeam();
      if (!this.teamState) {
        this.teamState = on ? 'on' : 'off';
      }
    } catch (e) {
      const code: string = e instanceof ApiError ? e.code : '';
      if (code === 'TEAM_LEAD_REQUIRED' || code === 'team-lead-required') {
        this.teamNote = T('only_the_main_session_can_switch');
      } else if (code === 'host-unavailable') {
        this.teamNote = T('dsh_on_this_computer_doesn_t_have');
      } else {
        this.teamNote = e instanceof ApiError ? e.userText() : (e as Error).message;
      }
    } finally {
      this.teamBusy = false;
    }
  }

  async loadForge(): Promise<void> {
    if (!this.client) {
      return;
    }
    this.forgeLoading = true;
    this.forgeText = '';
    this.forgeNote = '';
    try {
      const caps: Record<string, Object> = await this.client.forgeCapabilities();
      if (caps['available'] !== true) {
        const reason: string = typeof caps['reason'] === 'string' ? caps['reason'] as string : '';
        this.forgeNote = T('dsh_on_this_computer_doesn_t_mount') + (reason ? `（${reason}）` : '');
        return;
      }
      const st: Record<string, Object> = await this.client.worktreeState(this.sessionId);
      const view: Record<string, Object> = {};
      if (st['worktree'] !== undefined) {
        view['worktree'] = st['worktree'];
      }
      if (st['capabilities'] !== undefined) {
        view['capabilities'] = st['capabilities'];
      }
      this.forgeText = prettyJson(JSON.stringify(view));
    } catch (e) {
      const code: string = e instanceof ApiError ? e.code : '';
      this.forgeNote = code === 'host-unavailable' || code === 'not-found' ?
        T('dsh_on_this_computer_doesn_t_support') :
        (e instanceof ApiError ? e.userText() : (e as Error).message);
    } finally {
      this.forgeLoading = false;
    }
  }

  /* ── 审批 / 提问 ─────────────────────────────────────────────── */

  async decideApproval(a: ApprovalRequest, outcome: string, reason: string): Promise<void> {
    if (!this.client || this.interactionBusy) {
      return;
    }
    this.interactionBusy = true;
    this.interactionError = '';
    try {
      await this.client.respondApproval(a.rpcId, this.sessionId, a.approvalId, outcome, reason);
      // 宿主随后推 approval/resolved 收卡；这里先乐观收掉，避免重复点按
      this.approvals = this.approvals.filter((x: ApprovalRequest) => x.approvalId !== a.approvalId);
    } catch (e) {
      this.interactionError = e instanceof ApiError ? e.userText() : (T('commit_failed') + (e as Error).message);
    } finally {
      this.interactionBusy = false;
    }
  }

  async answerQuestion(q: QuestionRequest, answers: QuestionAnswer[]): Promise<void> {
    if (!this.client || this.interactionBusy) {
      return;
    }
    this.interactionBusy = true;
    this.interactionError = '';
    try {
      await this.client.respondQuestion(q.rpcId, this.sessionId, answers);
      this.questions = this.questions.filter((x: QuestionRequest) => x.rpcId !== q.rpcId);
    } catch (e) {
      this.interactionError = e instanceof ApiError ? e.userText() : (T('commit_failed') + (e as Error).message);
    } finally {
      this.interactionBusy = false;
    }
  }

  /* ── 过程详情 / 文件 / 会话操作 ───────────────────────────────── */

  async openStep(step: TurnStep): Promise<void> {
    if (!this.client) {
      return;
    }
    const placeholder: StepDetail = { kind: step.kind, name: step.name, state: step.state };
    this.stepDetail = placeholder;
    this.stepError = '';
    this.stepLoading = true;
    this.showStepSheet = true;
    try {
      this.stepDetail = await this.client.getStep(this.sessionId, step);
    } catch (e) {
      this.stepError = e instanceof ApiError ? e.userText() : (T('couldn_t_load_details') + (e as Error).message);
    } finally {
      this.stepLoading = false;
    }
  }

  private openSubagent(s: SubagentEntry): void {
    if (s.kind !== 'child') {
      promptAction.showToast({ message: s.reason === 'corrupt' ? T('this_subagents_record_is_corrupted') : T('this_subagent_is_unavailable_for_now') });
      return;
    }
    this.showMoreSheet = false;
    router.pushUrl({
      url: 'pages/SubagentPage',
      params: { 'rootSessionId': this.sessionId, 'entryJson': JSON.stringify(s) }
    });
  }

  private openPath(path: string): void {
    router.pushUrl({
      url: 'pages/FilePreviewPage',
      params: { 'path': path, 'sessionId': this.sessionId }
    });
  }

  async rename(): Promise<void> {
    const t: string = this.renameText.trim();
    if (!t || !this.client) {
      return;
    }
    try {
      await this.client.renameSession(this.sessionId, t);
      this.title = t;
      this.showMoreSheet = false;
      promptAction.showToast({ message: T('renamed') });
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('rename_failed') });
    }
  }

  private conversationText(): string {
    const parts: string[] = [];
    for (const m of this.messages) {
      const t: string = messageText(m);
      if (!t || m.kind) {
        continue;
      }
      parts.push((m.role === 'user' ? T('me') : T('assistant')) + t);
    }
    return parts.join('\n\n');
  }

  private statusLine(): string {
    if (this.connState === CONN_RECONNECTING) {
      return T('connection_lost_trying_to_reconnect');
    }
    if (this.stopping) {
      return T('stopping');
    }
    if (this.running) {
      return T('in_progress');
    }
    return '';
  }

  /* ── 视图 ───────────────────────────────────────────────────── */

  @Builder
  header() {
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
      Column() {
        Text(this.title)
          .fontSize(FontSize.TITLE)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.statusLine()) {
          Text(this.statusLine())
            .fontSize(FontSize.CAPTION)
            .fontColor(this.connState === CONN_RECONNECTING ? $r('app.color.warning') : $r('app.color.text_tertiary'))
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      if (this.subagents.length > 0) {
        Text(TF('subagent', this.subagents.length))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: Space.S, right: Space.S, top: 4, bottom: 4 })
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CHIP)
          .onClick(() => {
            this.renameText = this.title;
            this.showMoreSheet = true;
          })
      }
      Text('⋯')
        .fontSize(22)
        .fontColor($r('app.color.text_primary'))
        .width(Size.ICON_HIT)
        .height(Size.ICON_HIT)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.renameText = this.title;
          this.showMoreSheet = true;
        })
    }
    .width('100%')
    .height(Size.HEADER)
    .padding({ left: Space.XS, right: Space.XS })
    .bindSheet(this.showMoreSheet, this.moreSheet(), {
      height: SheetSize.MEDIUM,
      dragBar: true,
      onDisappear: () => {
        this.showMoreSheet = false;
      }
    })
  }

  @Builder
  tailItem() {
    Column() {
      if (this.summaryVisible()) {
        this.summaryCard()
      }
      if (this.liveSteps.length > 0) {
        ProcessView({
          steps: this.liveSteps,
          live: this.running,
          onOpenStep: (step: TurnStep) => {
            void this.openStep(step);
          }
        })
          .padding({ left: Space.PAGE, right: Space.PAGE })
      }
      if (this.streamingText) {
        Column() {
          Row() {
            AiTag()
          }
          .width('100%')
          .margin({ bottom: Space.XS })
          MarkdownView({ text: this.streamingText + ' ▍', baseSize: FontSize.BODY, aiMark: true })
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
      } else if (this.running && this.liveSteps.length === 0) {
        Row() {
          LoadingProgress().width(18).height(18).color($r('app.color.text_tertiary'))
          Text(T('thinking_3'))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ left: Space.S })
        }
        .padding({ left: Space.PAGE, top: Space.S })
      }
      Column().height(Space.L)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** 1.0.6 本轮结束摘要卡：这一轮改了哪些文件（可看 diff）、产出文件还在不在、停止交代。 */
  @Builder
  summaryCard() {
    Column() {
      Row() {
        Text('≡')
          .fontSize(FontSize.ROW)
          .fontColor($r('app.color.accent'))
          .margin({ right: Space.S })
        Column() {
          Row({ space: Space.S }) {
            Text(TF('turn_summary_turn', this.summary !== null ? this.summary.turn : 0))
              .fontSize(FontSize.ROW)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
            AiTag()
          }
          Text(this.summaryLine())
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        if (this.summaryLoading) {
          LoadingProgress().width(16).height(16).color($r('app.color.text_tertiary'))
        }
        Text(this.summaryOpen ? '︿' : '﹀')
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ left: Space.S })
      }
      .width('100%')
      .onClick(() => {
        this.summaryOpen = !this.summaryOpen;
        if (this.summaryOpen && this.summary !== null && !this.summary.loaded) {
          void this.loadSummary();
        }
      })
      if (this.summaryOpen && this.summary !== null && this.summary.loaded) {
        if (this.summary.stop !== null) {
          this.summaryList(T('what_was_done'), this.summary.stop.did, false)
          this.summaryList(T('what_was_seen'), this.summary.stop.saw, false)
          this.summaryList(T('unfinished'), this.summary.stop.unfinished, true)
          if (this.summary.stop.closing) {
            Text(T('last_thought') + this.summary.stop.closing)
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_secondary'))
              .maxLines(4)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .margin({ top: Space.S })
          }
        }
        if (this.summaryFiles().length > 0) {
          Text(T('changed_files') + (this.summary.changesTruncated ? T('incomplete') : ''))
            .fontSize(FontSize.SECTION)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .width('100%')
            .margin({ top: Space.S })
          ForEach(this.summaryFiles(), (f: TurnFileChange) => {
            Row() {
              Column() {
                Text(baseName(f.path))
                  .fontSize(FontSize.SECTION)
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(f.path)
                  .fontSize(FontSize.MICRO)
                  .fontColor($r('app.color.text_tertiary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              if (this.countOf(f.path) !== null && (this.countOf(f.path) as TurnFileChange).added !== undefined) {
                Text(`+${(this.countOf(f.path) as TurnFileChange).added}`)
                  .fontSize(FontSize.CAPTION)
                  .fontColor($r('app.color.success'))
                  .margin({ left: Space.XS })
              }
              if (this.countOf(f.path) !== null && (this.countOf(f.path) as TurnFileChange).removed !== undefined) {
                Text(`-${(this.countOf(f.path) as TurnFileChange).removed}`)
                  .fontSize(FontSize.CAPTION)
                  .fontColor($r('app.color.danger'))
                  .margin({ left: Space.XS })
              }
              if (this.artifactOf(f.path) !== null) {
                Text(this.artifactLabel(this.artifactOf(f.path) as ArtifactState))
                  .fontSize(FontSize.MICRO)
                  .fontColor((this.artifactOf(f.path) as ArtifactState).status === 'ok' ?
                    $r('app.color.success') : $r('app.color.warning'))
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .backgroundColor($r('app.color.field'))
                  .borderRadius(Radius.BADGE)
                  .margin({ left: Space.XS })
              }
            }
            .width('100%')
            .padding({ top: Space.XS, bottom: Space.XS })
            .onClick(() => {
              this.openChange(f);
            })
          }, (f: TurnFileChange) => f.path)
        }
        if (this.summary.changesError) {
          Text(T('couldn_t_read_change_details') + this.summary.changesError)
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.danger'))
            .width('100%')
            .margin({ top: Space.XS })
        }
        if (this.extraArtifacts().length > 0) {
          Text(T('output_files'))
            .fontSize(FontSize.SECTION)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .width('100%')
            .margin({ top: Space.S })
          ForEach(this.extraArtifacts(), (a: ArtifactState) => {
            Row() {
              Text(a.path)
                .fontSize(FontSize.SECTION)
                .fontColor($r('app.color.text_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              Text(this.artifactLabel(a))
                .fontSize(FontSize.MICRO)
                .fontColor(a.status === 'ok' ? $r('app.color.success') : $r('app.color.warning'))
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .backgroundColor($r('app.color.field'))
                .borderRadius(Radius.BADGE)
            }
            .width('100%')
            .padding({ top: Space.XS, bottom: Space.XS })
            .onClick(() => {
              if (a.status === 'ok') {
                this.openPath(a.path);
              }
            })
          }, (a: ArtifactState) => a.path)
        }
        Text(T('refresh_summary'))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.accent'))
          .padding({ top: Space.S, bottom: 2 })
          .onClick(() => {
            const s0: RunSummary | null = this.summary;
            if (s0 !== null) {
              const reset: RunSummary = {
                turn: s0.turn,
                fileCounts: s0.fileCounts,
                outcome: s0.outcome,
                loaded: false,
                stop: null,
                changes: [],
                changesTruncated: false,
                changesError: '',
                artifacts: []
              };
              this.summary = reset;
              void this.loadSummary();
            }
          })
      }
    }
    .width('100%')
    .padding(Space.M)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
  }

  @Builder
  summaryList(title: string, items: string[], danger: boolean) {
    if (items.length > 0) {
      Text(title)
        .fontSize(FontSize.SECTION)
        .fontWeight(FontWeight.Medium)
        .fontColor(danger ? $r('app.color.danger') : $r('app.color.text_primary'))
        .width('100%')
        .margin({ top: Space.S })
      ForEach(items, (it: string) => {
        Text('· ' + it)
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
      }, (it: string, i: number) => `${i}:${it}`)
    }
  }

  /** 1.0.6 排队条：运行中追加的「排队」消息，宿主处理前可编辑、撤回，或改为立即插话。 */
  @Builder
  queueDock() {
    if (this.queue.length > 0) {
      Column() {
        Text(TF('queued_sent_in_order_after_this_turn', this.queue.length))
          .fontSize(FontSize.CAPTION)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
        ForEach(this.queue, (q: QueueItem) => {
          Row() {
            Text(q.text ? q.text : T('non_text_content'))
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_primary'))
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            this.queueChip(T('edit_2'), false, () => {
              this.openQueueEdit(q);
            })
            if (this.running) {
              this.queueChip(T('steer'), false, () => {
                void this.queueAct(q, 'steer', '');
              })
            }
            this.queueChip(T('withdraw'), true, () => {
              void this.confirmQueueRemove(q);
            })
          }
          .width('100%')
          .margin({ top: Space.XS })
        }, (q: QueueItem) => `${q.id}:${q.text.length}`)
      }
      .width('100%')
      .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
      .backgroundColor($r('app.color.bg_subtle'))
      .borderRadius(Radius.GROUP)
      .margin({ left: Space.M, right: Space.M, bottom: Space.S })
      .opacity(this.queueBusy ? 0.6 : 1)
    }
  }

  @Builder
  queueChip(label: string, danger: boolean, action: () => void) {
    Text(label)
      .fontSize(FontSize.CAPTION)
      .fontColor(danger ? $r('app.color.danger') : $r('app.color.accent'))
      .padding({ left: Space.S, right: Space.S, top: 4, bottom: 4 })
      .backgroundColor($r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .margin({ left: Space.XS })
      .onClick(() => {
        action();
      })
  }

  @Builder
  queueEditSheet() {
    Column() {
      Text(T('edit_queued_message'))
        .fontSize(FontSize.HEADER)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .width('100%')
      TextArea({ text: this.queueEditText })
        .width('100%')
        .constraintSize({ minHeight: 96, maxHeight: 240 })
        .fontSize(FontSize.BODY)
        .backgroundColor($r('app.color.field'))
        .borderRadius(Radius.CONTROL)
        .margin({ top: Space.M })
        .onChange((v: string) => {
          this.queueEditText = v;
        })
      Button(T('save'), { type: ButtonType.Normal })
        .width('100%')
        .height(Size.INLINE)
        .backgroundColor($r('app.color.accent'))
        .fontColor($r('app.color.text_on_accent'))
        .borderRadius(Radius.CONTROL)
        .margin({ top: Space.M })
        .enabled(this.queueEditText.trim().length > 0)
        .onClick(() => {
          this.saveQueueEdit();
        })
    }
    .width('100%')
    .height('100%')
    .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
    .backgroundColor($r('app.color.surface'))
  }

  @Builder
  diffSheet() {
    Column() {
      Row() {
        Text(baseName(this.diffFile.path))
          .fontSize(FontSize.HEADER)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(T('open_file'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            this.showDiffSheet = false;
            this.openPath(this.diffFile.path);
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.S })
      DiffView({
        path: this.diffFile.path,
        oldText: this.diffFile.oldText !== undefined ? this.diffFile.oldText : '',
        newText: this.diffFile.newText !== undefined ? this.diffFile.newText : '',
        unified: ''
      })
        .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.surface'))
  }

  @Builder
  extraSheet() {
    Scroll() {
      Column() {
        if (this.extraMode === 'side') {
          Text(T('side_question_doesn_t_interrupt_the'))
            .fontSize(FontSize.HEADER)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .width('100%')
          Text(T('ask_a_question_about_this_session_it'))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .margin({ top: Space.XS })
          TextArea({ placeholder: T('e_g_what_did_that_error_just_now'), text: this.sideText })
            .width('100%')
            .constraintSize({ minHeight: 72, maxHeight: 160 })
            .fontSize(FontSize.BODY)
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CONTROL)
            .margin({ top: Space.M })
            .onChange((v: string) => {
              this.sideText = v;
            })
          Button(this.sideBusy ? T('asking') : T('ask'), { type: ButtonType.Normal })
            .width('100%')
            .height(Size.INLINE)
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .borderRadius(Radius.CONTROL)
            .margin({ top: Space.M })
            .enabled(!this.sideBusy && this.sideText.trim().length > 0)
            .onClick(() => {
              void this.askSide();
            })
          if (this.sideAnswer) {
            Column() {
              Row() {
                AiTag()
                Blank()
                Text(T('copy'))
                  .fontSize(FontSize.CAPTION)
                  .fontColor($r('app.color.text_tertiary'))
                  .onClick(() => {
                    copyAiText(this.sideAnswer, T('copied'));
                  })
              }
              .width('100%')
              .margin({ bottom: Space.XS })
              MarkdownView({ text: this.sideAnswer, baseSize: FontSize.BODY, aiMark: true })
            }
            .width('100%')
            .margin({ top: Space.M })
          }
          if (this.sideNote) {
            Text(this.sideNote)
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.warning'))
              .backgroundColor($r('app.color.warning_surface'))
              .borderRadius(Radius.CONTROL)
              .padding(Space.M)
              .width('100%')
              .margin({ top: Space.M })
          }
        } else if (this.extraMode === 'team') {
          Text(T('team_mode'))
            .fontSize(FontSize.HEADER)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .width('100%')
          Text(T('when_on_the_ai_in_this_session_can'))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .margin({ top: Space.XS })
          Text(this.teamAvailable === 'no' ? T('this_computer_doesn_t_have_the_agent') :
            (this.teamState === 'on' ? T('current_on') : (this.teamState === 'off' ? T('current_off') : T('current_status_unavailable'))))
            .fontSize(FontSize.ROW)
            .fontColor(this.teamState === 'on' ? $r('app.color.success') : $r('app.color.text_secondary'))
            .width('100%')
            .margin({ top: Space.M })
          Row() {
            Button(T('on'), { type: ButtonType.Normal })
              .layoutWeight(1)
              .height(Size.INLINE)
              .backgroundColor($r('app.color.accent'))
              .fontColor($r('app.color.text_on_accent'))
              .borderRadius(Radius.CONTROL)
              .enabled(!this.teamBusy && this.teamState !== 'on' && this.teamAvailable !== 'no')
              .onClick(() => {
                void this.setTeam(true);
              })
            Button(T('close'), { type: ButtonType.Normal })
              .layoutWeight(1)
              .height(Size.INLINE)
              .backgroundColor($r('app.color.field'))
              .fontColor($r('app.color.text_primary'))
              .borderRadius(Radius.CONTROL)
              .margin({ left: Space.S })
              .enabled(!this.teamBusy && this.teamState !== 'off' && this.teamAvailable !== 'no')
              .onClick(() => {
                void this.setTeam(false);
              })
          }
          .width('100%')
          .margin({ top: Space.M })
          if (this.teamNote) {
            Text(this.teamNote)
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.warning'))
              .width('100%')
              .margin({ top: Space.M })
          }
        } else if (this.extraMode === 'forge') {
          Text(T('forge_worktrees'))
            .fontSize(FontSize.HEADER)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .width('100%')
          Text(T('read_only_shows_the_official'))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .margin({ top: Space.XS })
          if (this.forgeLoading) {
            LoadingProgress().width(24).height(24).color($r('app.color.text_tertiary')).margin({ top: Space.M })
          }
          if (this.forgeNote) {
            Text(this.forgeNote)
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.warning'))
              .width('100%')
              .margin({ top: Space.M })
          }
          if (this.forgeText) {
            Text(this.forgeText)
              .fontSize(FontSize.CAPTION)
              .fontFamily('monospace')
              .fontColor($r('app.color.text_primary'))
              .copyOption(CopyOptions.LocalDevice)
              .width('100%')
              .padding(Space.M)
              .backgroundColor($r('app.color.field'))
              .borderRadius(Radius.CONTROL)
              .margin({ top: Space.M })
          }
          Text(T('refresh'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.accent'))
            .padding({ top: Space.M })
            .onClick(() => {
              void this.loadForge();
            })
        }
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.XXL })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .backgroundColor($r('app.color.surface'))
  }

  @Builder
  interactionDock() {
    if (this.approvals.length > 0) {
      ApprovalCard({
        request: this.approvals[0],
        busy: this.interactionBusy,
        errorText: this.interactionError,
        onDecide: (outcome: string, reason: string) => {
          void this.decideApproval(this.approvals[0], outcome, reason);
        }
      })
        .margin({ left: Space.M, right: Space.M, bottom: Space.S })
    } else if (this.questions.length > 0) {
      QuestionCard({
        request: this.questions[0],
        busy: this.interactionBusy,
        errorText: this.interactionError,
        onSubmit: (answers: QuestionAnswer[]) => {
          void this.answerQuestion(this.questions[0], answers);
        }
      })
        .margin({ left: Space.M, right: Space.M, bottom: Space.S })
    }
  }

  /** 运行中发送模式二选一：排队等本轮结束 / 插话立即打断当前轮次注入。 */
  @Builder
  sendModeChip(label: string, mode: string) {
    Text(label)
      .fontSize(FontSize.CAPTION)
      .fontColor(this.sendMode === mode ? $r('app.color.text_on_accent') : $r('app.color.text_secondary'))
      .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
      .backgroundColor(this.sendMode === mode ? $r('app.color.accent') : $r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .margin({ right: Space.S })
      .onClick(() => {
        this.sendMode = mode;
      })
  }

  @Builder
  inputBar() {
    Column() {
      if (this.attachments.length > 0 || this.attaching) {
        Scroll() {
          Row() {
            ForEach(this.keyedAttachments(), (k: KeyedAttachment) => {
              Stack({ alignContent: Alignment.TopEnd }) {
                Image(`data:${k.image.mediaType};base64,${k.image.data}`)
                  .width(Size.THUMB)
                  .height(Size.THUMB)
                  .objectFit(ImageFit.Cover)
                  .borderRadius(Radius.COMPACT)
                Text('×')
                  .fontSize(FontSize.ROW)
                  .fontColor(Color.White)
                  .width(22)
                  .height(22)
                  .textAlign(TextAlign.Center)
                  .backgroundColor($r('app.color.scrim'))
                  .borderRadius(11)
                  .margin(2)
                  .onClick(() => {
                    this.removeAttachment(k.image.id);
                  })
              }
              .margin({ right: Space.S })
            }, (k: KeyedAttachment) => k.key)
            if (this.attaching) {
              LoadingProgress().width(24).height(24).color($r('app.color.text_tertiary'))
            }
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .padding({ left: Space.M, right: Space.M, top: Space.S })
      }
      if (this.modelLabel()) {
        Row() {
          Text(this.modelLabel() + (this.pendingSel !== null ? T('applies_next_message') : ''))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: Space.S, right: Space.S, top: 4, bottom: 4 })
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CHIP)
            .onClick(() => {
              this.showModelSheet = true;
            })
        }
        .width('100%')
        .padding({ left: Space.M, right: Space.M, top: Space.S })
      }
      if (this.voiceStatus) {
        Text(this.voiceStatus)
          .fontSize(FontSize.CAPTION)
          .fontColor(this.voiceOn ? $r('app.color.accent') : $r('app.color.text_tertiary'))
          .width('100%')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .padding({ left: Space.M, right: Space.M, top: Space.S })
      }
      if (this.running) {
        Row() {
          this.sendModeChip(T('queue_after_this_turn'), 'queue')
          this.sendModeChip(T('steer_interrupt_and_inject_now'), 'steer')
        }
        .width('100%')
        .padding({ left: Space.M, right: Space.M, top: Space.S })
      }
      Row() {
        Text('＋')
          .fontSize(22)
          .fontColor($r('app.color.text_secondary'))
          .width(Size.ICON_HIT)
          .height(Size.ICON_HIT)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            void this.pickImages();
          })
        Text(this.voiceOn ? '■' : '🎤')
          .fontSize(this.voiceOn ? FontSize.ROW : 18)
          .fontColor(this.voiceOn ? $r('app.color.danger') : $r('app.color.text_secondary'))
          .width(Size.ICON_HIT)
          .height(Size.ICON_HIT)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            void this.toggleVoice();
          })
        TextArea({
          placeholder: this.running ?
            (this.sendMode === 'steer' ? T('steer_interrupt_the_current_turn_and') : T('add_a_note_queued_until_this_turn')) : T('message'),
          text: this.inputText
        })
          .layoutWeight(1)
          .constraintSize({ minHeight: 40, maxHeight: 132 })
          .fontSize(FontSize.BODY)
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .onChange((v: string) => {
            this.inputText = v;
          })
        if (this.running && !this.inputText.trim() && this.attachments.length === 0) {
          Button(this.stopping ? '…' : '■', { type: ButtonType.Circle })
            .width(40)
            .height(40)
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_on_accent'))
            .backgroundColor($r('app.color.danger'))
            .margin({ left: Space.S })
            .enabled(!this.stopping)
            .onClick(() => {
              void this.stop();
            })
        } else {
          Button('↑', { type: ButtonType.Circle })
            .width(40)
            .height(40)
            .fontSize(FontSize.H3)
            .fontColor($r('app.color.text_on_accent'))
            .backgroundColor($r('app.color.accent'))
            .margin({ left: Space.S })
            .enabled(!this.sending && !this.attaching &&
              (this.inputText.trim().length > 0 || this.attachments.length > 0))
            .opacity(!this.sending && (this.inputText.trim().length > 0 || this.attachments.length > 0) ? 1 : 0.4)
            .onClick(() => {
              void this.send();
            })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Bottom)
      .padding({ left: Space.XS, right: Space.M, top: Space.S, bottom: Space.M })
    }
    .width('100%')
    .backgroundColor($r('app.color.bg_end'))
    .border({ width: { top: 0.5 }, color: $r('app.color.divider') })
    .bindSheet(this.showModelSheet, this.modelSheet(), {
      height: SheetSize.MEDIUM,
      dragBar: true,
      onDisappear: () => {
        this.showModelSheet = false;
      }
    })
  }

  @Builder
  stepSheet() {
    Column() {
      StepDetailView({ detail: this.stepDetail, loading: this.stepLoading, errorText: this.stepError })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.surface'))
  }

  @Builder
  modelSheet() {
    Column() {
      Text(T('choose_model'))
        .fontSize(FontSize.HEADER)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.S })
      Text(T('only_this_session_takes_effect_with'))
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      List() {
        ForEach(this.modelRows(), (row: ModelRow) => {
          ListItem() {
            Column() {
              Row() {
                Column() {
                  Text(row.model.name)
                    .fontSize(FontSize.ROW)
                    .fontColor($r('app.color.text_primary'))
                  Text(row.group.name)
                    .fontSize(FontSize.CAPTION)
                    .fontColor($r('app.color.text_tertiary'))
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                if (this.isSelected(row)) {
                  Text('✓')
                    .fontSize(FontSize.ROW)
                    .fontColor($r('app.color.accent'))
                }
              }
              .width('100%')
              .constraintSize({ minHeight: Size.ROW })
              .onClick(() => {
                this.choose(row, '');
              })
              if (this.effortsOf(row).length > 0) {
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(this.effortsOf(row), (ef: ModelEffort) => {
                    Text(ef.name)
                      .fontSize(FontSize.CAPTION)
                      .fontColor(this.isSelected(row) && this.currentSelection() !== null &&
                        (this.currentSelection() as ModelSelection).reasoningEffort === ef.id ?
                        $r('app.color.accent') : $r('app.color.text_secondary'))
                      .padding({ left: Space.S, right: Space.S, top: 4, bottom: 4 })
                      .backgroundColor($r('app.color.field'))
                      .borderRadius(Radius.CHIP)
                      .margin({ right: Space.XS, bottom: Space.XS })
                      .onClick(() => {
                        this.choose(row, ef.id);
                      })
                  }, (ef: ModelEffort) => ef.id)
                }
                .width('100%')
              }
            }
            .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.XS, bottom: Space.XS })
          }
        }, (row: ModelRow) => row.key)
      }
      .layoutWeight(1)
      .divider({ strokeWidth: 0.5, color: $r('app.color.divider'), startMargin: Space.PAGE, endMargin: Space.PAGE })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.surface'))
  }

  @Builder
  moreSheet() {
    Scroll() {
      Column() {
        Text(T('session'))
          .fontSize(FontSize.HEADER)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .width('100%')
        Row() {
          TextInput({ placeholder: T('session_title'), text: this.renameText })
            .layoutWeight(1)
            .height(Size.INLINE)
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CONTROL)
            .onChange((v: string) => {
              this.renameText = v;
            })
          Button(T('rename'), { type: ButtonType.Normal })
            .height(Size.INLINE)
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .borderRadius(Radius.CONTROL)
            .margin({ left: Space.S })
            .onClick(() => {
              void this.rename();
            })
        }
        .width('100%')
        .margin({ top: Space.M })

        Column() {
          this.moreRow(T('copy_session_id'), () => {
            copyText(this.sessionId, T('session_id_copied'));
          })
          this.moreRow(T('copy_loaded_conversation_markdown'), () => {
            copyAiText(this.conversationText(), T('conversation_copied'));
          })
          this.moreRow(T('sync_session_artifacts'), () => {
            this.showMoreSheet = false;
            router.pushUrl({ url: 'pages/ArtifactsPage', params: { 'sessionId': this.sessionId } });
          })
          this.moreRow(T('sync_favorite_conversation'), () => {
            this.showMoreSheet = false;
            void this.favoriteConversation();
          })
          this.moreRow(T('reload_messages'), () => {
            this.showMoreSheet = false;
            void this.reloadFull();
          })
          if (this.models !== null) {
            this.moreRow(T('choose_model'), () => {
              this.showMoreSheet = false;
              this.showModelSheet = true;
            })
          }
          this.moreRow(T('side_question_doesn_t_interrupt_the'), () => {
            this.openExtra('side');
          })
          this.moreRow(T('team_mode'), () => {
            this.openExtra('team');
          })
          this.moreRow(T('forge_worktrees_read_only'), () => {
            this.openExtra('forge');
          })
        }
        .width('100%')
        .margin({ top: Space.M })
        .backgroundColor($r('app.color.bg_subtle'))
        .borderRadius(Radius.GROUP)

        if (this.subagents.length > 0) {
          Text(T('subagents'))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .margin({ top: Space.L, bottom: Space.XS })
          ForEach(this.subagents, (s: SubagentEntry) => {
            Column() {
              Text(s.label ? s.label : (s.name ? s.name : s.id))
                .fontSize(FontSize.ROW)
                .fontColor($r('app.color.text_primary'))
              Text(subagentLine(s))
                .fontSize(FontSize.CAPTION)
                .fontColor($r('app.color.text_tertiary'))
              if (s.description) {
                Text(s.description)
                  .fontSize(FontSize.SECTION)
                  .fontColor($r('app.color.text_secondary'))
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding({ top: Space.S, bottom: Space.S })
            .onClick(() => {
              this.openSubagent(s);
            })
          }, (s: SubagentEntry) => `${s.id}:${s.activity ? s.activity : ''}`)
          Text(T('tap_a_subagent_to_view_its'))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        }
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.XXL })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .backgroundColor($r('app.color.surface'))
  }

  async favoriteConversation(): Promise<void> {
    const text: string = this.conversationText();
    if (!text) {
      promptAction.showToast({ message: T('chat_no_conversation_to_favorite') });
      return;
    }
    await addFavorite(this.ctx(), {
      id: 'fav-' + Date.now().toString(),
      title: this.title ? this.title : T('chat_favorite_title'),
      body: withAiMarkUi(text),
      tags: T('chat_favorite_tag'),
      note: '',
      sessionId: this.sessionId,
      path: '',
      createdAt: Date.now()
    });
    promptAction.showToast({ message: T('chat_favorited_offline') });
  }

  /* ── 扩展卡片（1.0.9，extension_present 声明 + /extension/cards 回写） ── */

  async loadExtCards(): Promise<void> {
    if (!this.client || !this.sessionId) {
      return;
    }
    try {
      const r: Record<string, Object> = await this.client.extensionCards(this.sessionId);
      const list: ExtCardState[] = [];
      const raw: Object | undefined = r['cards'];
      if (Array.isArray(raw)) {
        for (const it of raw as Object[]) {
          if (it === null || typeof it !== 'object') {
            continue;
          }
          const o: Record<string, Object> = it as Record<string, Object>;
          const cardId: Object | undefined = o['cardId'];
          if (typeof cardId !== 'string' || !cardId) {
            continue;
          }
          const ext: Object | undefined = o['extension'];
          const ttl: Object | undefined = o['title'];
          const dtl: Object | undefined = o['detail'];
          const upd: Object | undefined = o['updatedAt'];
          const s: ExtCardState = {
            cardId: cardId,
            extension: typeof ext === 'string' ? ext : '',
            title: typeof ttl === 'string' ? ttl : '',
            detail: typeof dtl === 'string' ? dtl : '',
            updatedAt: typeof upd === 'number' ? upd : 0
          };
          list.push(s);
        }
      }
      this.extCardStates = list;
    } catch (e) {
      // 老宿主无 /extension/cards：卡只按声明时的标题/说明画，不报错
    }
  }

  /** 一条消息里 extension_present 声明的卡（回写状态按 cardId 覆盖标题/说明）。 */
  private extCardsOf(m: ChatMessage): ExtCardView[] {
    const out: ExtCardView[] = [];
    const blocks: ContentBlock[] = m.blocks ? m.blocks : [];
    for (let i = 0; i < blocks.length; i++) {
      const b: ContentBlock = blocks[i];
      if (b.type !== 'tool-call' || b.name !== 'extension_present' || !b.argsRaw) {
        continue;
      }
      let extension: string = '';
      let title: string = '';
      let detail: string = '';
      try {
        const v: Record<string, Object> = JSON.parse(b.argsRaw) as Record<string, Object>;
        const e: Object | undefined = v['extension'];
        const t: Object | undefined = v['title'];
        const d: Object | undefined = v['detail'];
        extension = typeof e === 'string' ? e : '';
        title = typeof t === 'string' ? t : '';
        detail = typeof d === 'string' ? d : '';
      } catch (err) {
        continue;
      }
      if (!extension && !title) {
        continue;
      }
      const cardId: string = b.callId ? b.callId : '';
      let updated: boolean = false;
      for (const s of this.extCardStates) {
        if (cardId && s.cardId === cardId) {
          if (s.title) {
            title = s.title;
          }
          if (s.detail) {
            detail = s.detail;
          }
          if (s.extension && !extension) {
            extension = s.extension;
          }
          updated = s.updatedAt > 0;
        }
      }
      const view: ExtCardView = {
        key: `${m.id}:ext:${i}:${cardId}:${title}:${detail}`,
        cardId: cardId,
        extension: extension,
        title: title,
        detail: detail,
        updated: updated
      };
      out.push(view);
    }
    return out;
  }

  @Builder
  extCard(c: ExtCardView) {
    Column() {
      Row() {
        Text(T('extcard_label'))
          .fontSize(FontSize.SECTION)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.accent'))
        if (c.extension) {
          Text(c.extension)
            .fontSize(FontSize.MICRO)
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.BADGE)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .margin({ left: Space.S })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (c.updated) {
          Text(T('extcard_updated'))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ left: Space.S })
        }
      }
      .width('100%')
      if (c.title) {
        Text(c.title)
          .fontSize(FontSize.ROW)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .width('100%')
          .margin({ top: Space.XS })
      }
      if (c.detail) {
        Text(c.detail)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .margin({ top: 2 })
      }
      Row() {
        Text(T('extcard_open'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CHIP)
          .onClick(() => {
            // 带 slug 进扩展页：当前扩展页按清单打开（slug 供其直达对应扩展）
            router.pushUrl({ url: 'pages/ExtensionsPage', params: { 'slug': c.extension } });
          })
      }
      .width('100%')
      .margin({ top: Space.S })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(Space.M)
    .backgroundColor($r('app.color.bg_subtle'))
    .border({ width: 1, color: $r('app.color.card_border') })
    .borderRadius(Radius.ROW)
    .margin({ bottom: Space.S })
  }

  @Builder
  moreRow(label: string, action: () => void) {
    Row() {
      Text(label)
        .fontSize(FontSize.ROW)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
      Text('›')
        .fontSize(FontSize.ROW)
        .fontColor($r('app.color.text_tertiary'))
    }
    .width('100%')
    .height(Size.ROW)
    .padding({ left: Space.M, right: Space.M })
    .onClick(() => {
      action();
    })
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        this.header()
        if (this.connState === CONN_RECONNECTING) {
          Text(T('connection_lost_trying_to_reconnect'))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.warning'))
            .backgroundColor($r('app.color.warning_surface'))
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ top: Space.XS, bottom: Space.XS })
        }
        if (this.errorText) {
          Text(this.errorText)
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.danger'))
            .width('100%')
            .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.XS })
        }
        Stack({ alignContent: Alignment.BottomEnd }) {
          List({ scroller: this.scroller }) {
            if (this.loadingOlder) {
              ListItem() {
                LoadingProgress().width(24).height(24).color($r('app.color.text_tertiary'))
              }
              .width('100%')
            }
            ForEach(this.messages, (m: ChatMessage) => {
              ListItem() {
                Column() {
                  MessageView({
                    message: m,
                    sessionId: this.sessionId,
                    marker: this.markerOf(m),
                    onOpenImage: (uri: string) => {
                      this.lightboxUri = uri;
                    },
                    onOpenStep: (step: TurnStep) => {
                      void this.openStep(step);
                    },
                    onOpenPath: (path: string) => {
                      this.openPath(path);
                    },
                    onRetry: (msg: ChatMessage) => {
                      void this.retry(msg);
                    }
                  })
                  ForEach(this.extCardsOf(m), (c: ExtCardView) => {
                    Column() {
                      this.extCard(c)
                    }
                    .width('100%')
                    .padding({ left: Space.PAGE, right: Space.PAGE })
                  }, (c: ExtCardView) => c.key)
                }
                .width('100%')
              }
            }, (m: ChatMessage) => this.keyOf(m))
            ListItem() {
              this.tailItem()
            }
          }
          .width('100%')
          .height('100%')
          .scrollBar(BarState.Auto)
          .onScrollIndex((start: number, end: number) => {
            this.firstVisible = start;
            const atBottom: boolean = end >= this.tailIndex();
            this.followTail = atBottom;
            if (atBottom) {
              this.showJumpToBottom = false;
            }
          })
          .onReachStart(() => {
            void this.loadOlder();
          })

          if (this.showJumpToBottom) {
            Text('↓')
              .fontSize(FontSize.H3)
              .fontColor($r('app.color.text_primary'))
              .width(40)
              .height(40)
              .textAlign(TextAlign.Center)
              .backgroundColor($r('app.color.surface_raised'))
              .borderRadius(20)
              .shadow({ radius: 8, color: $r('app.color.scrim') })
              .margin({ right: Space.L, bottom: Space.M })
              .onClick(() => {
                this.followTail = true;
                this.showJumpToBottom = false;
                this.scrollToEnd(true);
              })
          }
        }
        .layoutWeight(1)
        .width('100%')
        .bindSheet(this.showDiffSheet, this.diffSheet(), {
          height: SheetSize.LARGE,
          dragBar: true,
          onDisappear: () => {
            this.showDiffSheet = false;
          }
        })

        Column() {
          this.queueDock()
          this.interactionDock()
        }
        .width('100%')
        .bindSheet(this.showExtraSheet, this.extraSheet(), {
          height: SheetSize.MEDIUM,
          dragBar: true,
          onDisappear: () => {
            this.showExtraSheet = false;
          }
        })
        this.inputBar()
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.bg'))
      .bindSheet(this.showQueueEdit, this.queueEditSheet(), {
        height: SheetSize.MEDIUM,
        dragBar: true,
        onDisappear: () => {
          this.showQueueEdit = false;
        }
      })

      if (this.lightboxUri) {
        Stack() {
          Image(this.lightboxUri)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Contain)
        }
        .width('100%')
        .height('100%')
        .backgroundColor(Color.Black)
        .onClick(() => {
          this.lightboxUri = '';
        })
      }
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
    .bindSheet(this.showStepSheet, this.stepSheet(), {
      height: SheetSize.LARGE,
      dragBar: true,
      onDisappear: () => {
        this.showStepSheet = false;
      }
    })
  }
}
