/**
 * 子代理会话页：看子代理的对话，对「可继续」子代理续写与打断。
 *
 * 契约（宿主 lib/mobile/subagents.js、session-snapshot.js）：
 *  - 读：GET /session/messages?sessionId=<子会话>&parentSessionId=<父会话>&mode=<one-shot|continuable>
 *    （子会话必须带 durable 父地址才能读；mode=unknown / external 宿主不给读）。
 *    子代理没有独立的 SSE 订阅入口给手机，这里 3 秒一次 afterSeq 增量轮询（契约认可的等价通道）。
 *  - 续写：POST /subagents/prompt { parentSessionId, childSessionId, content, clientMessageId, delivery:'queue' }
 *  - 打断：POST /subagents/interrupt { parentSessionId, childSessionId }
 *  - 运行状态：GET /subagents?sessionId=<聊天页会话> 里该条目的 activity（running / inactive）。
 * 一次性（one-shot）子代理宿主不接受续话，页面只读。
 *
 * 路由参数：rootSessionId（聊天页会话）、entryJson（SubagentEntry）。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { ApiError, ChatMessage, MessagesResult, SubagentEntry, TurnStep } from '../common/Models';
import { b64urlEncode } from '../common/Bytes';
import { randomBytes } from '../common/E2ee';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { MessageView } from '../components/MessageView';
import { T } from '../common/I18n';

interface SubagentRouteParams {
  rootSessionId: string;
  entryJson: string;
}

const POLL_MS: number = 3000;
const PAGE_LIMIT: number = 80;

@Entry
@Component
struct SubagentPage {
  @State messages: ChatMessage[] = [];
  @State title: string = T('subagents');
  @State mode: string = '';
  @State running: boolean = false;
  @State targetOffline: boolean = false;
  @State inputText: string = '';
  @State sending: boolean = false;
  @State stopping: boolean = false;
  @State loading: boolean = true;
  @State errorText: string = '';
  private client: ApiClient | null = null;
  private rootSessionId: string = '';
  private parentSessionId: string = '';
  private childSessionId: string = '';
  private lastSeq: number = 0;
  private pollTimer: number = -1;
  private pollCount: number = 0;
  private pulling: boolean = false;
  private scroller: ListScroller = new ListScroller();

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const params = router.getParams() as SubagentRouteParams;
    this.rootSessionId = params.rootSessionId;
    try {
      const e: SubagentEntry = JSON.parse(params.entryJson) as SubagentEntry;
      this.applyEntry(e);
      this.childSessionId = e.id;
      this.parentSessionId = e.parentSessionId ? e.parentSessionId : this.rootSessionId;
      this.title = e.label ? e.label : (e.name ? e.name : e.id);
    } catch (err) {
      this.errorText = T('couldn_t_read_subagent_data_go_back');
      this.loading = false;
      return;
    }
    this.client = await openClient(this.ctx());
    if (!this.client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    await this.reload();
  }

  onPageShow(): void {
    this.startPolling();
  }

  onPageHide(): void {
    this.stopPolling();
  }

  aboutToDisappear(): void {
    this.stopPolling();
  }

  private applyEntry(e: SubagentEntry): void {
    this.mode = e.mode ? e.mode : '';
    this.running = e.activity === 'running';
    this.targetOffline = e.mode === 'continuable' && e.targetAvailable === false;
  }

  private canRead(): boolean {
    return this.mode === 'continuable' || this.mode === 'one-shot';
  }

  private canWrite(): boolean {
    return this.mode === 'continuable' && !this.targetOffline;
  }

  private startPolling(): void {
    if (this.pollTimer >= 0) {
      return;
    }
    this.pollTimer = setInterval(() => {
      void this.pull();
    }, POLL_MS);
  }

  private stopPolling(): void {
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  async reload(): Promise<void> {
    if (!this.client || !this.canRead()) {
      this.loading = false;
      if (!this.canRead()) {
        this.errorText = this.mode === 'external' ? T('this_is_an_external_agent_the_host') :
          T('the_host_hasn_t_detected_this');
      }
      return;
    }
    this.loading = true;
    try {
      const r: MessagesResult = await this.client.getSubagentMessages(this.childSessionId, this.parentSessionId,
        this.mode, 0, PAGE_LIMIT);
      this.messages = r.items;
      this.lastSeq = r.lastSeq;
      this.errorText = '';
      this.scrollToEnd();
    } catch (e) {
      this.errorText = e instanceof ApiError ? e.userText() : (T('failed_to_read_2') + (e as Error).message);
    } finally {
      this.loading = false;
    }
  }

  async pull(): Promise<void> {
    if (!this.client || this.pulling || !this.canRead()) {
      return;
    }
    this.pulling = true;
    try {
      const r: MessagesResult = await this.client.getSubagentMessages(this.childSessionId, this.parentSessionId,
        this.mode, this.lastSeq, PAGE_LIMIT);
      if (r.resyncRequired) {
        this.pulling = false;
        await this.reload();
        return;
      }
      if (r.items.length > 0) {
        this.merge(r.items);
        this.scrollToEnd();
      }
      if (r.lastSeq > this.lastSeq) {
        this.lastSeq = r.lastSeq;
      }
      this.pollCount += 1;
      if (this.pollCount % 2 === 0) {
        await this.refreshActivity();
      }
    } catch (e) {
      // 轮询失败不打断阅读，下一拍再试
    } finally {
      this.pulling = false;
    }
  }

  private merge(items: ChatMessage[]): void {
    const incomingCmids: string[] = [];
    for (const m of items) {
      if (m.clientMessageId) {
        incomingCmids.push(m.clientMessageId);
      }
    }
    const kept: ChatMessage[] = this.messages.filter((m: ChatMessage) => {
      if (m.localState !== undefined || m.id.startsWith('local-')) {
        return !(m.clientMessageId && incomingCmids.indexOf(m.clientMessageId) >= 0);
      }
      return !items.some((n: ChatMessage) => n.id === m.id);
    });
    this.messages = kept.concat(items);
  }

  async refreshActivity(): Promise<void> {
    if (!this.client) {
      return;
    }
    try {
      const list: SubagentEntry[] = await this.client.getSubagents(this.rootSessionId);
      const hit: SubagentEntry | undefined = list.find((e: SubagentEntry) => e.id === this.childSessionId);
      if (hit !== undefined) {
        this.applyEntry(hit);
      }
    } catch (e) {
      // 目录取不到时保持上次状态
    }
  }

  private scrollToEnd(): void {
    setTimeout(() => {
      if (this.messages.length > 0) {
        this.scroller.scrollToIndex(this.messages.length - 1);
      }
    }, 50);
  }

  async send(): Promise<void> {
    const text: string = this.inputText.trim();
    if (!this.client || !text || this.sending || !this.canWrite()) {
      return;
    }
    const cmid: string = 'hm-' + b64urlEncode(randomBytes(12));
    const local: ChatMessage = {
      id: 'local-' + cmid,
      role: 'user',
      text: text,
      time: Date.now(),
      clientMessageId: cmid,
      localState: 'sending'
    };
    this.messages = this.messages.concat([local]);
    this.inputText = '';
    this.sending = true;
    this.scrollToEnd();
    try {
      await this.client.promptSubagent(this.parentSessionId, this.childSessionId, text, cmid);
      this.messages = this.messages.map((m: ChatMessage) => {
        if (m.id === local.id) {
          const done: ChatMessage = {
            id: m.id, role: m.role, text: m.text, time: m.time, clientMessageId: m.clientMessageId
          };
          return done;
        }
        return m;
      });
      this.running = true;
      void this.pull();
    } catch (e) {
      this.messages = this.messages.filter((m: ChatMessage) => m.id !== local.id);
      this.inputText = text;
      const msg: string = e instanceof ApiError ? e.userText() : T('send_failed');
      promptAction.showToast({ message: msg });
    } finally {
      this.sending = false;
    }
  }

  async interrupt(): Promise<void> {
    if (!this.client || this.stopping || this.mode !== 'continuable') {
      return;
    }
    let ok: boolean = false;
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: T('interrupt_subagent'),
        message: T('stop_this_subagents_current_turn'),
        buttons: [
          { text: T('cancel'), color: '#7A7D83' },
          { text: T('interrupt'), color: '#B3261E' }
        ]
      });
      ok = res.index === 1;
    } catch (e) {
      ok = false;
    }
    if (!ok) {
      return;
    }
    this.stopping = true;
    try {
      await this.client.interruptSubagent(this.parentSessionId, this.childSessionId);
      promptAction.showToast({ message: T('interrupt_requested') });
      this.running = false;
      await this.refreshActivity();
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('interrupt_failed') });
    } finally {
      this.stopping = false;
    }
  }

  private statusLine(): string {
    const modeText: string = this.mode === 'continuable' ? T('can_continue') : (this.mode === 'one-shot' ? T('one_off_read_only') :
      (this.mode === 'external' ? T('external_agent') : T('mode_unknown')));
    const act: string = this.running ? T('running') : T('idle');
    return `${modeText} · ${act}${this.targetOffline ? T('target_offline') : ''}`;
  }

  private keyOf(m: ChatMessage): string {
    return `${m.id}:${m.seq !== undefined ? m.seq : ''}:${m.localState ? m.localState : ''}:${m.text ? m.text.length : 0}`;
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
        Column() {
          Text(this.title)
            .fontSize(FontSize.TITLE)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.statusLine())
            .fontSize(FontSize.CAPTION)
            .fontColor(this.running ? $r('app.color.accent') : $r('app.color.text_tertiary'))
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        if (this.mode === 'continuable' && this.running) {
          Text(this.stopping ? T('interrupting') : T('interrupt'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.danger'))
            .padding(Space.S)
            .onClick(() => {
              void this.interrupt();
            })
        }
        Text(T('refresh'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            void this.reload();
            void this.refreshActivity();
          })
      }
      .width('100%')
      .height(Size.HEADER)
      .padding({ left: Space.XS, right: Space.S })

      if (this.errorText) {
        Text(this.errorText)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.danger'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }

      if (this.loading && this.messages.length === 0) {
        Column() {
          LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
        }
        .layoutWeight(1)
        .width('100%')
      } else {
        List({ scroller: this.scroller }) {
          ForEach(this.messages, (m: ChatMessage) => {
            ListItem() {
              MessageView({
                message: m,
                sessionId: this.childSessionId,
                onOpenImage: (uri: string) => {
                },
                onOpenStep: (step: TurnStep) => {
                  promptAction.showToast({ message: T('view_subagent_step_details_on_the') });
                },
                onOpenPath: (path: string) => {
                  router.pushUrl({ url: 'pages/FilePreviewPage', params: { 'path': path, 'sessionId': this.rootSessionId } });
                },
                onRetry: (msg: ChatMessage) => {
                }
              })
            }
          }, (m: ChatMessage) => this.keyOf(m))
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Auto)
      }

      if (this.canWrite()) {
        Row() {
          TextArea({ placeholder: this.running ? T('add_a_note_queued_for_the_subagent') : T('send_the_subagent_another_message'), text: this.inputText })
            .layoutWeight(1)
            .constraintSize({ minHeight: Size.INLINE, maxHeight: 120 })
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CONTROL)
            .onChange((v: string) => {
              this.inputText = v;
            })
          Button(this.sending ? '…' : T('send'), { type: ButtonType.Normal })
            .height(Size.INLINE)
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .borderRadius(Radius.CONTROL)
            .margin({ left: Space.S })
            .enabled(!this.sending && this.inputText.trim().length > 0)
            .onClick(() => {
              void this.send();
            })
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.M })
        .alignItems(VerticalAlign.Bottom)
      } else if (this.mode === 'one-shot') {
        Text(T('a_one_off_subagent_ends_when_it'))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding(Space.M)
      } else if (this.targetOffline) {
        Text(T('the_continuation_target_isn_t_online'))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding(Space.M)
      }
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
  }
}
