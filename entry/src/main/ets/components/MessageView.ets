/**
 * 一条会话消息的渲染。
 *  - 用户消息：靠右气泡（纯文本，可选择复制）+ 图片；开启本轮的那条下面挂本轮「过程」清单。
 *  - 助手消息：铺满宽度的 Markdown 正文 + 图片 + 交付文件 + 特殊工具卡（计划、任务进度、定时任务）。
 *  - 系统行（kind）：命令回执、本轮出错、上下文压缩、重试、定时唤醒、已停止、问答回执等。
 * 1.1.1：每条助手消息正文上方持续显示「AI 生成」标签（AiTag）；「复制」与长按选择复制都附「（内容由 AI 生成）」。
 * 普通工具调用不在正文里重复画：它们已经在「过程」清单里，点开看详情。
 */
import { ChatMessage, ContentBlock, MessageImage, PresentedFile, QuestionAnswer, QuestionReply, QuestionReplyItem,
  TodoPhase, TurnStep } from '../common/Models';
import { FontSize, Radius, Space } from '../common/Design';
import { baseName, copyAiText } from '../common/Util';
import { AiTag } from './Ui';
import { MarkdownView } from './MarkdownView';
import { MessageImageView } from './MessageImageView';
import { ProcessView } from './ProcessView';
import { T, TF } from '../common/I18n';

interface KeyedImage {
  image: MessageImage;
  key: string;
}

interface KeyedFile {
  file: PresentedFile;
  key: string;
}

interface KeyedCard {
  block: ContentBlock;
  key: string;
}

interface QaLine {
  question: string;
  answer: string;
  key: string;
}

/** 消息正文纯文本：顶层 text 优先，否则拼 text 块。 */
export function messageText(m: ChatMessage): string {
  if (typeof m.text === 'string' && m.text) {
    return m.text;
  }
  if (Array.isArray(m.blocks)) {
    const parts: string[] = [];
    for (const b of m.blocks) {
      if (b.type === 'text' && typeof b.text === 'string') {
        parts.push(b.text);
      }
    }
    return parts.join('\n');
  }
  return '';
}

function planOf(argsRaw: string): string {
  try {
    const v: Record<string, Object> = JSON.parse(argsRaw) as Record<string, Object>;
    const p: Object | undefined = v['plan'];
    return typeof p === 'string' ? p as string : '';
  } catch (e) {
    return '';
  }
}

function scheduleTitleOf(output: string): string {
  try {
    const v: Record<string, Object> = JSON.parse(output) as Record<string, Object>;
    const t: Object | undefined = v['title'];
    if (typeof t === 'string') {
      return t as string;
    }
    const rec: Object | undefined = v['record'];
    if (rec !== undefined && typeof rec === 'object') {
      const t2: Object | undefined = (rec as Record<string, Object>)['title'];
      return typeof t2 === 'string' ? t2 as string : '';
    }
  } catch (e) {
    return '';
  }
  return '';
}

@Component
export struct MessageView {
  @Prop message: ChatMessage = { id: '' };
  @Prop sessionId: string = '';
  /** 宿主行上的插话 / 排队标记（1.0.6）：'steer' 已插话注入当前步 | 'queue' 已排队到下一轮 | ''。 */
  @Prop marker: string = '';
  onOpenImage: (uri: string) => void = (uri: string) => {
  };
  onOpenStep: (step: TurnStep) => void = (step: TurnStep) => {
  };
  onOpenPath: (path: string) => void = (path: string) => {
  };
  onRetry: (m: ChatMessage) => void = (m: ChatMessage) => {
  };

  private images(): KeyedImage[] {
    const out: KeyedImage[] = [];
    const list: MessageImage[] = this.message.images ? this.message.images : [];
    for (let i = 0; i < list.length; i++) {
      const img: MessageImage = list[i];
      const k: KeyedImage = { image: img, key: `${i}:${img.attachmentId ? img.attachmentId : (img.data ? img.data.length : 0)}` };
      out.push(k);
    }
    return out;
  }

  private files(): KeyedFile[] {
    const out: KeyedFile[] = [];
    const list: PresentedFile[] = this.message.presentedFiles ? this.message.presentedFiles : [];
    for (let i = 0; i < list.length; i++) {
      const k: KeyedFile = { file: list[i], key: `${i}:${list[i].path}` };
      out.push(k);
    }
    return out;
  }

  /** 正文里值得单独出卡的工具调用（其余在过程清单里）。 */
  private cards(): KeyedCard[] {
    const out: KeyedCard[] = [];
    const list: ContentBlock[] = this.message.blocks ? this.message.blocks : [];
    for (let i = 0; i < list.length; i++) {
      const b: ContentBlock = list[i];
      if (b.type !== 'tool-call') {
        continue;
      }
      if ((b.name === 'exit_plan_mode' && b.argsRaw && planOf(b.argsRaw)) || (b.name === 'todo_write' && b.phase) ||
        (b.name === 'schedule_create' && b.state === 'ok')) {
        const k: KeyedCard = { block: b, key: `${i}:${b.callId ? b.callId : ''}:${b.state ? b.state : ''}` };
        out.push(k);
      }
    }
    return out;
  }

  /** 助手消息里有用户看得见的内容（正文 / 特殊工具卡 / 图片 / 交付文件）才挂「AI 生成」标签。 */
  private hasAiContent(): boolean {
    return messageText(this.message).length > 0 || this.cards().length > 0 || this.images().length > 0 ||
      this.files().length > 0;
  }

  private qaLines(): QaLine[] {
    const out: QaLine[] = [];
    const qr: QuestionReply | undefined = this.message.questionReply;
    if (qr === undefined) {
      return out;
    }
    for (let i = 0; i < qr.questions.length; i++) {
      const q: QuestionReplyItem = qr.questions[i];
      let answer: string = '';
      for (const a of qr.answers) {
        if (a.id === q.id) {
          answer = this.answerText(a);
        }
      }
      const line: QaLine = { question: q.header ? q.header : q.question, answer: answer, key: `${i}:${q.id}` };
      out.push(line);
    }
    return out;
  }

  private processSteps(): TurnStep[] {
    return this.message.turnProcess ? this.message.turnProcess.steps : [];
  }

  private phaseOf(b: ContentBlock): TodoPhase {
    if (b.phase) {
      return b.phase;
    }
    const empty: TodoPhase = { index: 0, total: 1, label: '' };
    return empty;
  }

  private answerText(a: QuestionAnswer): string {
    const parts: string[] = a.selected.slice(0);
    if (a.custom) {
      parts.push(a.custom);
    }
    return parts.length > 0 ? parts.join('、') : T('skipped');
  }

  private systemText(): string {
    const m: ChatMessage = this.message;
    const kind: string = m.kind ? m.kind : '';
    if (kind === 'turn-error') {
      return m.message ? TF('turn_failed_2', m.message) : T('turn_failed');
    }
    if (kind === 'compaction') {
      return m.status === 'running' ? T('compacting_context') : T('context_compacted');
    }
    if (kind === 'retry') {
      return T('model_call_failed_retrying');
    }
    if (kind === 'wake') {
      return m.text ? TF('schedule_wake_up_2', m.text) : T('schedule_wake_up');
    }
    if (kind === 'command') {
      return m.name ? TF('ran', m.name) : T('command_run');
    }
    if (kind === 'max-tokens') {
      return T('reply_hit_the_length_limit');
    }
    if (kind === 'turn-aborted') {
      return T('turn_stopped');
    }
    return m.text ? m.text : `（${kind}）`;
  }

  @Builder
  imagesRow() {
    if (this.images().length > 0) {
      Flex({ wrap: FlexWrap.Wrap, justifyContent: this.message.role === 'user' ? FlexAlign.End : FlexAlign.Start }) {
        ForEach(this.images(), (k: KeyedImage) => {
          MessageImageView({
            sessionId: this.sessionId,
            image: k.image,
            compact: this.images().length > 1,
            onOpen: (uri: string) => {
              this.onOpenImage(uri);
            }
          })
            .margin({ right: Space.XS, bottom: Space.XS })
        }, (k: KeyedImage) => k.key)
      }
      .width('100%')
    }
  }

  @Builder
  toolCard(b: ContentBlock) {
    Column() {
      if (b.name === 'exit_plan_mode') {
        Text(T('plan'))
          .fontSize(FontSize.SECTION)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.accent'))
        MarkdownView({ text: planOf(b.argsRaw ? b.argsRaw : ''), baseSize: FontSize.ROW, aiMark: true })
      } else if (b.name === 'todo_write') {
        Row() {
          Text(TF('task', this.phaseOf(b).index, this.phaseOf(b).total))
            .fontSize(FontSize.SECTION)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.accent'))
          Text(this.phaseOf(b).label)
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
            .margin({ left: Space.S })
        }
        .width('100%')
        Progress({ value: Math.max(0, this.phaseOf(b).index - 1), total: this.phaseOf(b).total, type: ProgressType.Linear })
          .color($r('app.color.accent'))
          .width('100%')
          .margin({ top: Space.XS })
      } else {
        Text(TF('schedule_created_2', scheduleTitleOf(b.output ? b.output : '') ? '：' + scheduleTitleOf(b.output ? b.output : '') : ''))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary'))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(Space.M)
    .backgroundColor($r('app.color.bg_subtle'))
    .borderRadius(Radius.ROW)
    .margin({ top: Space.XS, bottom: Space.XS })
  }

  @Builder
  filesRow() {
    if (this.files().length > 0) {
      Column() {
        ForEach(this.files(), (k: KeyedFile) => {
          Row() {
            Text('📄')
              .fontSize(FontSize.ROW)
              .margin({ right: Space.S })
            Text(k.file.name ? k.file.name : baseName(k.file.path))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.text_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .ellipsisMode(EllipsisMode.CENTER)
              .layoutWeight(1)
            Text(T('preview'))
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.accent'))
          }
          .width('100%')
          .height(44)
          .padding({ left: Space.M, right: Space.M })
          .backgroundColor($r('app.color.bg_subtle'))
          .borderRadius(Radius.ROW)
          .margin({ top: Space.XS })
          .onClick(() => {
            this.onOpenPath(k.file.path);
          })
        }, (k: KeyedFile) => k.key)
      }
      .width('100%')
    }
  }

  build() {
    Column() {
      if (this.message.kind === 'question-reply') {
        Column() {
          ForEach(this.qaLines(), (l: QaLine) => {
            Column() {
              Text(l.question)
                .fontSize(FontSize.SECTION)
                .fontColor($r('app.color.text_secondary'))
              Text(l.answer)
                .fontSize(FontSize.ROW)
                .fontColor($r('app.color.text_primary'))
                .margin({ top: 2 })
            }
            .alignItems(HorizontalAlign.End)
            .margin({ bottom: Space.XS })
          }, (l: QaLine) => l.key)
        }
        .alignItems(HorizontalAlign.End)
        .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
        .backgroundColor($r('app.color.user_bubble'))
        .borderRadius(Radius.GROUP)
        .constraintSize({ maxWidth: '85%' })
      } else if (this.message.kind) {
        Text(this.systemText())
          .fontSize(FontSize.SECTION)
          .fontColor(this.message.kind === 'turn-error' ? $r('app.color.danger') : $r('app.color.text_tertiary'))
          .textAlign(TextAlign.Center)
          .width('100%')
          .padding({ top: Space.XS, bottom: Space.XS })
      } else if (this.message.role === 'user') {
        Column() {
          this.imagesRow()
          if (messageText(this.message)) {
            Text(messageText(this.message))
              .fontSize(FontSize.BODY)
              .lineHeight(22)
              .fontColor($r('app.color.text_primary'))
              .copyOption(CopyOptions.LocalDevice)
              .padding({ left: Space.M, right: Space.M, top: 10, bottom: 10 })
              .backgroundColor($r('app.color.user_bubble'))
              .borderRadius(Radius.GROUP)
          }
          if (this.message.localState === 'sending') {
            Text(this.message.localMode === 'steer' ? T('steering') :
              (this.message.localMode === 'queue' ? T('queuing') : T('sending')))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ top: 2 })
          } else if (this.message.localState === 'sent' && this.message.localMode) {
            // 宿主行到达后本地行会被替换掉，这个标记只在等待确认期间短暂存在
            Text(this.message.localMode === 'steer' ? T('steered_in') : T('queued_until_this_turn_ends'))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ top: 2 })
          } else if (this.message.localState === undefined && this.marker) {
            Text(this.marker === 'steer' ? T('steered_into_the_current_step') : T('queued_handled_next_turn'))
              .fontSize(FontSize.CAPTION)
              .fontColor(this.marker === 'steer' ? $r('app.color.accent') : $r('app.color.text_secondary'))
              .padding({ left: Space.S, right: Space.S, top: 2, bottom: 2 })
              .backgroundColor($r('app.color.field'))
              .borderRadius(Radius.CHIP)
              .margin({ top: 2 })
          } else if (this.message.localState === 'failed') {
            Text(T('send_failed_tap_to_retry'))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.danger'))
              .margin({ top: 2 })
              .onClick(() => {
                this.onRetry(this.message);
              })
          }
        }
        .alignItems(HorizontalAlign.End)
        .constraintSize({ maxWidth: '85%' })
      } else {
        Column() {
          if (this.hasAiContent()) {
            Row() {
              AiTag()
            }
            .width('100%')
            .margin({ bottom: Space.XS })
          }
          if (messageText(this.message)) {
            MarkdownView({ text: messageText(this.message), baseSize: FontSize.BODY, aiMark: true })
          }
          ForEach(this.cards(), (k: KeyedCard) => {
            this.toolCard(k.block)
          }, (k: KeyedCard) => k.key)
          this.imagesRow()
          this.filesRow()
          if (messageText(this.message)) {
            Row() {
              Text(T('copy'))
                .fontSize(FontSize.CAPTION)
                .fontColor($r('app.color.text_tertiary'))
                .padding({ top: Space.XS, bottom: Space.XS, right: Space.M })
                .onClick(() => {
                  copyAiText(messageText(this.message), T('copied'));
                })
            }
            .width('100%')
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }

      if (this.processSteps().length > 0) {
        ProcessView({
          steps: this.processSteps(),
          live: false,
          onOpenStep: (step: TurnStep) => {
            this.onOpenStep(step);
          }
        })
          .margin({ top: Space.S })
      }
    }
    .width('100%')
    .alignItems(this.message.role === 'user' || this.message.kind === 'question-reply' ? HorizontalAlign.End :
      HorizontalAlign.Start)
    .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.S })
  }
}
