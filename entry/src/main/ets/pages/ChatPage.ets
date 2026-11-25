/**
 * 聊天页。
 *
 * 读：先拉 /session/messages 全量尾段（limit 50），再开 /session/stream 订阅；
 * 流断了自动回落到 4 秒一次的 afterSeq 增量轮询（契约 §5 明示：轮询是官方认可
 * 的等价通道）。流式呈现：assistant/chunk 帧的 text 增量实时拼进「正在回复」
 * 气泡；assistant/message 到达后以 /session/messages 的定稿为准回拉对齐。
 *
 * 写：/session/send，必带 clientMessageId（宿主按它去重，网络重试不重复触发）；
 * 乐观上屏一条本地 user 消息，靠回拉的 clientMessageId 对上后去重。
 * 进页即 /session/read 清掉「有新回复」标记。停止按钮走 /session/stop。
 *
 * 第一期范围外（第二期，见 README）：审批 question 点按、图片/文件附件发送、
 * 模型切换、消息内 presentedFiles 的打开。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient, GetMessagesOpts, SseConnection } from '../common/ApiClient';
import {
  ApiError, ChatMessage, DeviceIdentity, HostSession, MessagesResult
} from '../common/Models';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { b64urlEncode } from '../common/Bytes';
import { randomBytes } from '../common/E2ee';

interface ChatRouteParams {
  sessionId: string;
  title: string;
}

/** 把一条消息渲染成纯文本：优先顶层 text，否则拼 blocks 里的 text 块。 */
function messageText(m: ChatMessage): string {
  if (typeof m.text === 'string' && m.text) {
    return m.text;
  }
  if (Array.isArray(m.blocks)) {
    const parts: string[] = [];
    for (const b of m.blocks) {
      if (b.type === 'text' && typeof b.text === 'string') {
        parts.push(b.text);
      } else if (b.type === 'image') {
        parts.push('[图片]');
      }
    }
    return parts.join('');
  }
  return '';
}

@Entry
@Component
struct ChatPage {
  @State messages: ChatMessage[] = [];
  @State inputText: string = '';
  @State sending: boolean = false;
  @State streamingText: string = '';
  @State running: boolean = false;
  @State statusText: string = '';
  private sessionId: string = '';
  private title: string = '';
  private client: ApiClient | null = null;
  private lastSeq: number = 0;
  private stream: SseConnection | null = null;
  private pollTimer: number = -1;
  private scroller: ListScroller = new ListScroller();

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const params = router.getParams() as ChatRouteParams;
    this.sessionId = params.sessionId;
    this.title = params.title ? params.title : '会话';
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
    await this.reloadFull();
    void this.client.markRead(this.sessionId).catch(() => {
      // 标记已读失败不挡聊天
    });
    this.openStream();
  }

  aboutToDisappear(): void {
    this.closeStream();
    this.stopPolling();
  }

  private scrollToEnd(): void {
    this.scroller.scrollToIndex(this.messages.length + (this.streamingText ? 1 : 0), false,
      ScrollAlign.END);
  }

  async reloadFull(): Promise<void> {
    if (!this.client) {
      return;
    }
    try {
      const result: MessagesResult = await this.client.getMessages(this.sessionId, { limit: 50 } as GetMessagesOpts);
      this.messages = result.items;
      this.lastSeq = result.lastSeq;
      this.statusText = '';
      this.scrollToEnd();
    } catch (e) {
      this.statusText = e instanceof ApiError ? e.userText() : ('拉取消息失败：' + (e as Error).message);
    }
  }

  /** 增量回拉：把 lastSeq 之后的新消息并进来（按 id/clientMessageId 去重）。 */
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
      if (result.items.length > 0) {
        const known: Set<string> = new Set<string>();
        for (const m of this.messages) {
          known.add(m.id);
          if (m.clientMessageId) {
            known.add('cm:' + m.clientMessageId);
          }
        }
        const fresh: ChatMessage[] = result.items.filter((m: ChatMessage) => {
          if (known.has(m.id)) {
            return false;
          }
          if (m.clientMessageId && known.has('cm:' + m.clientMessageId)) {
            return false;
          }
          return true;
        });
        if (fresh.length > 0) {
          this.messages = this.messages.concat(fresh);
          this.scrollToEnd();
        }
        this.lastSeq = Math.max(this.lastSeq, result.lastSeq);
      }
    } catch (e) {
      // 轮询/回拉失败静默，等下一轮；流通道的状态提示在 onError 里给
    }
  }

  private openStream(): void {
    if (!this.client) {
      return;
    }
    void this.client.openSessionStream(this.sessionId, this.lastSeq, {
      onPayload: (payload: Record<string, Object>) => {
        void this.handlePayload(payload);
      },
      onError: (message: string) => {
        this.statusText = message + '，已切换为轮询刷新';
        this.startPolling();
      },
      onClose: () => {
        this.startPolling();
      }
    }).then((conn: SseConnection) => {
      this.stream = conn;
    }).catch(() => {
      this.startPolling();
    });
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
    }, 4000);
  }

  private stopPolling(): void {
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private async handlePayload(payload: Record<string, Object>): Promise<void> {
    const type: string = typeof payload['type'] === 'string' ? payload['type'] as string : '';
    if (type === 'assistant/chunk') {
      // data.chunk = { index, type:'text-delta', text } —— 只拼文本增量
      const data: Object | undefined = payload['data'];
      if (data !== undefined && typeof data === 'object') {
        const chunk: Object | undefined = (data as Record<string, Object>)['chunk'];
        if (chunk !== undefined && typeof chunk === 'object') {
          const c: Record<string, Object> = chunk as Record<string, Object>;
          if (c['type'] === 'text-delta' && typeof c['text'] === 'string') {
            this.running = true;
            this.streamingText += c['text'] as string;
            this.scrollToEnd();
          }
        }
      }
      return;
    }
    if (type === 'assistant/message' || type === 'session/resync-required' || type === '') {
      // 整条定稿/要求重同步/会话事件原样帧：都以消息接口回拉为准对齐
      this.streamingText = '';
      this.running = false;
      await this.pullIncremental();
      return;
    }
    if (type === 'session/heartbeat' || type === 'session/live-steps' || type === 'session/turn-facts' ||
      type === 'session/workflow-runs' || type === 'session/queue' || type === 'session/jobs') {
      return; // 第一期不渲染过程细节，忽略即可
    }
    // 其余会话事件帧：保守回拉一次
    await this.pullIncremental();
  }

  async send(): Promise<void> {
    const text: string = this.inputText.trim();
    if (!text || !this.client || this.sending) {
      return;
    }
    this.sending = true;
    const clientMessageId: string = b64urlEncode(randomBytes(12));
    const optimistic: ChatMessage = {
      id: 'local-' + clientMessageId,
      role: 'user',
      text: text,
      clientMessageId: clientMessageId,
      time: Date.now()
    };
    this.messages = this.messages.concat([optimistic]);
    this.inputText = '';
    this.scrollToEnd();
    try {
      await this.client.sendMessage(this.sessionId, text, clientMessageId);
      this.running = true;
      await this.pullIncremental();
    } catch (e) {
      promptAction.showToast({
        message: e instanceof ApiError ? e.userText() : ('发送失败：' + (e as Error).message)
      });
    } finally {
      this.sending = false;
    }
  }

  async stop(): Promise<void> {
    if (!this.client) {
      return;
    }
    try {
      await this.client.stopSession(this.sessionId);
      this.running = false;
      this.streamingText = '';
    } catch (e) {
      promptAction.showToast({
        message: e instanceof ApiError ? e.userText() : '停止失败'
      });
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
        Text(this.title)
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.running) {
          Button('停止')
            .height(36)
            .onClick(() => {
              void this.stop();
            })
        }
      }
      .width('100%')
      .padding({ left: 8, right: 12, top: 10, bottom: 6 })

      if (this.statusText) {
        Text(this.statusText)
          .fontSize(12)
          .fontColor('#B00020')
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 4 })
      }

      List({ scroller: this.scroller }) {
        ForEach(this.messages, (m: ChatMessage) => {
          ListItem() {
            if (m.kind) {
              // 特殊行：命令回执 / 本轮出错 / 压缩 / 追问回复等，第一期统一弱化呈现
              Text(m.kind === 'turn-error' ? '（本轮出错）' : `（${m.kind}）`)
                .fontSize(12)
                .fontColor('#999999')
                .width('100%')
                .textAlign(TextAlign.Center)
                .margin({ top: 6, bottom: 6 })
            } else if (m.role === 'user') {
              Row() {
                Text(messageText(m))
                  .fontSize(15)
                  .backgroundColor('#DCF2DC')
                  .borderRadius(10)
                  .padding({ left: 12, right: 12, top: 8, bottom: 8 })
                  .constraintSize({ maxWidth: '78%' })
              }
              .width('100%')
              .justifyContent(FlexAlign.End)
              .padding({ left: 16, right: 16, top: 4, bottom: 4 })
            } else {
              Row() {
                Text(messageText(m))
                  .fontSize(15)
                  .backgroundColor('#F1F1F4')
                  .borderRadius(10)
                  .padding({ left: 12, right: 12, top: 8, bottom: 8 })
                  .constraintSize({ maxWidth: '85%' })
              }
              .width('100%')
              .justifyContent(FlexAlign.Start)
              .padding({ left: 16, right: 16, top: 4, bottom: 4 })
            }
          }
        }, (m: ChatMessage) => m.id)
        if (this.streamingText) {
          ListItem() {
            Row() {
              Text(this.streamingText + ' ▌')
                .fontSize(15)
                .fontColor('#333333')
                .backgroundColor('#EEF4FB')
                .borderRadius(10)
                .padding({ left: 12, right: 12, top: 8, bottom: 8 })
                .constraintSize({ maxWidth: '85%' })
            }
            .width('100%')
            .justifyContent(FlexAlign.Start)
            .padding({ left: 16, right: 16, top: 4, bottom: 4 })
          }
        }
      }
      .layoutWeight(1)
      .width('100%')

      Row() {
        TextInput({ placeholder: '发消息…', text: this.inputText })
          .layoutWeight(1)
          .height(44)
          .onChange((v: string) => {
            this.inputText = v;
          })
          .onSubmit(() => {
            void this.send();
          })
        Button(this.sending ? '发送中' : '发送')
          .height(44)
          .margin({ left: 8 })
          .enabled(!this.sending && this.inputText.trim().length > 0)
          .onClick(() => {
            void this.send();
          })
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 8, bottom: 12 })
    }
    .width('100%')
    .height('100%')
  }
}
