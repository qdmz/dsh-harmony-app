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
  ApiError, ApprovalRequest, AttachmentData, ChatMessage, DeviceIdentity, HostSession, MessageImage, MessagesResult,
  ModelEffort, ModelEntry, ModelGroup, ModelSelection, ModelsInfo, OutgoingImage, QuestionAnswer, QuestionRequest,
  StepDetail, SubagentEntry, TurnStep
} from '../common/Models';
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
import { copyText } from '../common/Util';
import { MessageView, messageText } from '../components/MessageView';
import { ProcessView } from '../components/ProcessView';
import { StepDetailView } from '../components/StepDetailView';
import { ApprovalCard } from '../components/ApprovalCard';
import { QuestionCard } from '../components/QuestionCard';
import { MarkdownView } from '../components/MarkdownView';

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

function subagentLine(s: SubagentEntry): string {
  if (s.kind !== 'child') {
    return s.reason === 'corrupt' ? '记录损坏' : (s.reason === 'unsupported' ? '不受支持' : '不可用');
  }
  const mode: string = s.mode === 'continuable' ? '可继续' : (s.mode === 'one-shot' ? '一次性' :
    (s.mode === 'external' ? '外部' : '模式未知'));
  return `${s.activity === 'running' ? '运行中' : '空闲'} · ${mode}`;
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

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  /* ── 生命周期 ─────────────────────────────────────────────────────── */

  async aboutToAppear(): Promise<void> {
    const params = router.getParams() as ChatRouteParams;
    this.sessionId = params.sessionId;
    this.title = params.title ? params.title : '会话';
    this.running = params.running === true;
    const ctx = this.ctx();
    const session: HostSession | null = await loadHostSession(ctx);
    if (!session) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    this.hostId = session.instanceId;
    const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, 'HarmonyOS 手机');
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
    this.visible = true;
    this.openStream();
    this.startWatchdog();
  }

  onPageShow(): void {
    if (!this.client) {
      return;
    }
    this.visible = true;
    void this.loadSubagents(); // 从子代理页回来时活动状态可能变了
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
    this.rememberScroll();
    this.persistNow();
    // 离开前台就收掉长连接，回来再续（省电；断线续传靠 lastSeq）
    this.closeStream();
    this.stopPolling();
    this.stopWatchdog();
    this.clearReconnect();
  }

  aboutToDisappear(): void {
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
    if (this.showStepSheet || this.showModelSheet || this.showMoreSheet) {
      this.showStepSheet = false;
      this.showModelSheet = false;
      this.showMoreSheet = false;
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
    return `${m.id}|${m.seq ? m.seq : 0}|${text}|${steps}|${imgs}|${files}|${m.localState ? m.localState : ''}|${m.localMode ? m.localMode : ''}|${m.status ? m.status : ''}`;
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
      this.errorText = '拉取消息失败：' + (e as Error).message;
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
      await this.refreshTail();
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
    if (type === 'session/turn-facts' || type === 'session/workflow-runs' || type === 'session/queue' ||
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
      if (wasRunning) {
        promptAction.showToast({
          message: mode === 'steer' ? '已插话：立即注入当前轮次' : '已排队：等本轮结束再发送'
        });
      }
      await this.pullIncremental();
      void this.loadModels();
    } catch (e) {
      this.setLocalState(cmId, 'failed');
      promptAction.showToast({
        message: e instanceof ApiError ? e.userText() : ('发送失败：' + (e as Error).message)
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
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : '停止失败' });
    }
  }

  async pickImages(): Promise<void> {
    if (this.attaching) {
      return;
    }
    const room: number = MAX_ATTACHMENTS - this.attachments.length;
    if (room <= 0) {
      promptAction.showToast({ message: `一次最多 ${MAX_ATTACHMENTS} 张图片` });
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
          promptAction.showToast({ message: '有一张图片读取失败，已跳过' });
        }
      }
    } catch (e) {
      promptAction.showToast({ message: '打开图库失败：' + (e as Error).message });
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
    promptAction.showToast({ message: '已选择，下一条消息生效' });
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
      this.interactionError = e instanceof ApiError ? e.userText() : ('提交失败：' + (e as Error).message);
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
      this.interactionError = e instanceof ApiError ? e.userText() : ('提交失败：' + (e as Error).message);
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
      this.stepError = e instanceof ApiError ? e.userText() : ('取详情失败：' + (e as Error).message);
    } finally {
      this.stepLoading = false;
    }
  }

  private openSubagent(s: SubagentEntry): void {
    if (s.kind !== 'child') {
      promptAction.showToast({ message: s.reason === 'corrupt' ? '这个子代理的记录已损坏' : '这个子代理暂时不可用' });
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
      promptAction.showToast({ message: '已重命名' });
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : '重命名失败' });
    }
  }

  private conversationText(): string {
    const parts: string[] = [];
    for (const m of this.messages) {
      const t: string = messageText(m);
      if (!t || m.kind) {
        continue;
      }
      parts.push((m.role === 'user' ? '## 我\n\n' : '## 助手\n\n') + t);
    }
    return parts.join('\n\n');
  }

  private statusLine(): string {
    if (this.connState === CONN_RECONNECTING) {
      return '连接中断，正在尝试重连';
    }
    if (this.stopping) {
      return '正在停止…';
    }
    if (this.running) {
      return '进行中';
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
        Text(`子代理 ${this.subagents.length}`)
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
          MarkdownView({ text: this.streamingText + ' ▍', baseSize: FontSize.BODY })
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
      } else if (this.running && this.liveSteps.length === 0) {
        Row() {
          LoadingProgress().width(18).height(18).color($r('app.color.text_tertiary'))
          Text('正在思考…')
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
          Text(this.modelLabel() + (this.pendingSel !== null ? '（下一条生效）' : ''))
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
      if (this.running) {
        Row() {
          this.sendModeChip('排队 · 等本轮结束', 'queue')
          this.sendModeChip('插话 · 立即打断注入', 'steer')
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
        TextArea({
          placeholder: this.running ?
            (this.sendMode === 'steer' ? '插话一句（立即打断当前轮次注入）' : '补充一句（排队，等本轮结束）') : '发消息…',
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
    .backgroundColor($r('app.color.bg'))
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
      Text('选择模型')
        .fontSize(FontSize.HEADER)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.S })
      Text('只改这个会话，下一条消息发出时生效')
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
        Text('会话')
          .fontSize(FontSize.HEADER)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .width('100%')
        Row() {
          TextInput({ placeholder: '会话标题', text: this.renameText })
            .layoutWeight(1)
            .height(Size.INLINE)
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CONTROL)
            .onChange((v: string) => {
              this.renameText = v;
            })
          Button('重命名', { type: ButtonType.Normal })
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
          this.moreRow('复制会话 ID', () => {
            copyText(this.sessionId, '会话 ID 已复制');
          })
          this.moreRow('复制已加载的对话（Markdown）', () => {
            copyText(this.conversationText(), '对话已复制');
          })
          this.moreRow('会话产物（mp4 / html / 文件）', () => {
            this.showMoreSheet = false;
            router.pushUrl({ url: 'pages/ArtifactsPage', params: { 'sessionId': this.sessionId } });
          })
          this.moreRow('收藏本会话对话', () => {
            this.showMoreSheet = false;
            void this.favoriteConversation();
          })
          this.moreRow('重新拉取消息', () => {
            this.showMoreSheet = false;
            void this.reloadFull();
          })
          if (this.models !== null) {
            this.moreRow('选择模型', () => {
              this.showMoreSheet = false;
              this.showModelSheet = true;
            })
          }
        }
        .width('100%')
        .margin({ top: Space.M })
        .backgroundColor($r('app.color.bg_subtle'))
        .borderRadius(Radius.GROUP)

        if (this.subagents.length > 0) {
          Text('子代理')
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
          Text('点一个子代理查看对话；「可继续」的子代理可以续写或打断')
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
      promptAction.showToast({ message: '还没有可收藏的对话' });
      return;
    }
    await addFavorite(this.ctx(), {
      id: 'fav-' + Date.now().toString(),
      title: this.title ? this.title : '会话收藏',
      body: text,
      tags: '会话',
      note: '',
      sessionId: this.sessionId,
      path: '',
      createdAt: Date.now()
    });
    promptAction.showToast({ message: '已收藏到离线库' });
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
          Text('连接中断，正在尝试重连')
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
                MessageView({
                  message: m,
                  sessionId: this.sessionId,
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

        this.interactionDock()
        this.inputBar()
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.bg'))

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
    .backgroundColor($r('app.color.bg'))
    .bindSheet(this.showStepSheet, this.stepSheet(), {
      height: SheetSize.LARGE,
      dragBar: true,
      onDisappear: () => {
        this.showStepSheet = false;
      }
    })
  }
}
