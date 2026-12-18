/**
 * 提问卡（question/requested）：ask_user_question 的多题逐页作答，以及计划评审（intent.kind = plan-review）。
 *
 * 作答规则（宿主 questions.js normalizeAnswers）：每题恰好一条 { id, selected[], custom? }。
 *  - 单选：选项与「其他（自定义）」互斥；多选：选项可多选，自定义可并存；
 *  - 跳过：selected 为空数组；
 *  - 计划评审：「同意」提交 intent.approve 指定的选项文字，「要求修改」走自定义文字。
 * 草稿只在本卡内；提交成功后由 question/resolved 帧收卡。
 */
import { QuestionAnswer, QuestionItem, QuestionOption, QuestionRequest } from '../common/Models';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { MarkdownView } from './MarkdownView';
import { T } from '../common/I18n';

interface KeyedOption {
  option: QuestionOption;
  key: string;
}

@Component
export struct QuestionCard {
  @Prop request: QuestionRequest = { sessionId: '', rpcId: '', questions: [] };
  @Prop busy: boolean = false;
  @Prop errorText: string = '';
  @State page: number = 0;
  /** 每题的选择（按题序）。 */
  @State selected: string[][] = [];
  @State custom: string[] = [];
  @State showDetail: boolean = false;
  onSubmit: (answers: QuestionAnswer[]) => void = (answers: QuestionAnswer[]) => {
  };

  aboutToAppear(): void {
    const sel: string[][] = [];
    const cus: string[] = [];
    for (let i = 0; i < this.request.questions.length; i++) {
      sel.push([]);
      cus.push('');
    }
    this.selected = sel;
    this.custom = cus;
  }

  private current(): QuestionItem {
    const qs: QuestionItem[] = this.request.questions;
    const idx: number = Math.min(this.page, Math.max(0, qs.length - 1));
    return qs[idx];
  }

  private isPlanReview(): boolean {
    return this.request.questions.length > 0 && this.current().intentKind === 'plan-review';
  }

  private options(): KeyedOption[] {
    const out: KeyedOption[] = [];
    const list: QuestionOption[] = this.current().options;
    for (let i = 0; i < list.length; i++) {
      const k: KeyedOption = { option: list[i], key: `${this.page}:${i}:${list[i].label}` };
      out.push(k);
    }
    return out;
  }

  private selOf(page: number): string[] {
    return page < this.selected.length ? this.selected[page] : [];
  }

  private customOf(page: number): string {
    return page < this.custom.length ? this.custom[page] : '';
  }

  private isChosen(label: string): boolean {
    return this.selOf(this.page).indexOf(label) >= 0;
  }

  private toggle(label: string): void {
    const q: QuestionItem = this.current();
    const next: string[][] = this.selected.slice(0);
    let cur: string[] = this.selOf(this.page).slice(0);
    if (q.multiSelect) {
      const at: number = cur.indexOf(label);
      if (at >= 0) {
        cur.splice(at, 1);
      } else {
        cur.push(label);
      }
    } else {
      cur = cur.length === 1 && cur[0] === label ? [] : [label];
      // 单选：选项与自定义互斥
      const cus: string[] = this.custom.slice(0);
      cus[this.page] = '';
      this.custom = cus;
    }
    next[this.page] = cur;
    this.selected = next;
  }

  private setCustom(v: string): void {
    const cus: string[] = this.custom.slice(0);
    cus[this.page] = v;
    this.custom = cus;
    if (!this.current().multiSelect && v.length > 0) {
      const next: string[][] = this.selected.slice(0);
      next[this.page] = [];
      this.selected = next;
    }
  }

  private buildAnswers(): QuestionAnswer[] {
    const out: QuestionAnswer[] = [];
    for (let i = 0; i < this.request.questions.length; i++) {
      const q: QuestionItem = this.request.questions[i];
      const a: QuestionAnswer = { id: q.id, selected: this.selOf(i).slice(0) };
      const c: string = this.customOf(i).trim();
      if (c) {
        a.custom = c;
      }
      out.push(a);
    }
    return out;
  }

  private submitPlan(approve: boolean): void {
    const q: QuestionItem = this.current();
    const a: QuestionAnswer = { id: q.id, selected: [] };
    if (approve) {
      const label: string = q.intentApprove ? q.intentApprove : (q.options.length > 0 ? q.options[0].label : '');
      a.selected = label ? [label] : [];
    } else {
      const c: string = this.customOf(this.page).trim();
      a.custom = c ? c : T('please_revise_the_plan');
    }
    this.onSubmit([a]);
  }

  private isLast(): boolean {
    return this.page >= this.request.questions.length - 1;
  }

  build() {
    Column() {
      Row() {
        Text(this.isPlanReview() ? T('plan_awaiting_review') : (this.current().header ? this.current().header : T('needs_your_answer')))
          .fontSize(FontSize.SECTION)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.accent'))
          .layoutWeight(1)
        if (this.request.questions.length > 1) {
          Text(`${this.page + 1}/${this.request.questions.length}`)
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
        }
      }
      .width('100%')

      Text(this.current().question)
        .fontSize(FontSize.ROW)
        .fontColor($r('app.color.text_primary'))
        .margin({ top: Space.XS })
        .width('100%')

      if (this.current().detail) {
        Text(this.showDetail ? T('hide_details') : (this.isPlanReview() ? T('view_full_plan') : T('view_details')))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.accent'))
          .margin({ top: Space.XS })
          .onClick(() => {
            this.showDetail = !this.showDetail;
          })
        if (this.showDetail) {
          Scroll() {
            MarkdownView({ text: this.current().detail, baseSize: FontSize.COMPACT })
          }
          .width('100%')
          .constraintSize({ maxHeight: 280 })
          .align(Alignment.TopStart)
          .padding(Space.S)
          .backgroundColor($r('app.color.bg_subtle'))
          .borderRadius(Radius.COMPACT)
          .margin({ top: Space.XS })
        }
      }

      if (!this.isPlanReview()) {
        Column() {
          ForEach(this.options(), (k: KeyedOption) => {
            Row() {
              Text(this.isChosen(k.option.label) ? (this.current().multiSelect ? '☑' : '◉') :
                (this.current().multiSelect ? '☐' : '○'))
                .fontSize(FontSize.ROW)
                .fontColor(this.isChosen(k.option.label) ? $r('app.color.accent') : $r('app.color.text_tertiary'))
                .width(24)
              Column() {
                Text(k.option.label)
                  .fontSize(FontSize.ROW)
                  .fontColor($r('app.color.text_primary'))
                if (k.option.description) {
                  Text(k.option.description)
                    .fontSize(FontSize.SECTION)
                    .fontColor($r('app.color.text_secondary'))
                    .margin({ top: 2 })
                }
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .constraintSize({ minHeight: Size.ROW })
            .padding({ left: Space.S, right: Space.S, top: Space.XS, bottom: Space.XS })
            .backgroundColor(this.isChosen(k.option.label) ? $r('app.color.accent_surface') : $r('app.color.field'))
            .borderRadius(Radius.CONTROL)
            .margin({ top: Space.XS })
            .onClick(() => {
              this.toggle(k.option.label);
            })
          }, (k: KeyedOption) => k.key)
        }
        .width('100%')
        .margin({ top: Space.XS })
      }

      TextInput({
        placeholder: this.isPlanReview() ? T('requested_changes_submitted_when_you') : T('other_answer_optional'),
        text: this.customOf(this.page)
      })
        .height(Size.INLINE)
        .fontSize(FontSize.ROW)
        .backgroundColor($r('app.color.field'))
        .borderRadius(Radius.CONTROL)
        .margin({ top: Space.S })
        .onChange((v: string) => {
          this.setCustom(v);
        })

      if (this.errorText) {
        Text(this.errorText)
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.danger'))
          .margin({ top: Space.S })
          .width('100%')
      }

      if (this.isPlanReview()) {
        Row() {
          Button(T('request_changes'), { type: ButtonType.Normal })
            .height(Size.INLINE)
            .layoutWeight(1)
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_primary'))
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CONTROL)
            .enabled(!this.busy)
            .onClick(() => {
              this.submitPlan(false);
            })
          Button(this.busy ? T('committing') : T('approve_plan'), { type: ButtonType.Normal })
            .height(Size.INLINE)
            .layoutWeight(1)
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_on_accent'))
            .backgroundColor($r('app.color.accent'))
            .borderRadius(Radius.CONTROL)
            .margin({ left: Space.S })
            .enabled(!this.busy)
            .onClick(() => {
              this.submitPlan(true);
            })
        }
        .width('100%')
        .margin({ top: Space.M })
      } else {
        Row() {
          if (this.page > 0) {
            Button(T('previous'), { type: ButtonType.Normal })
              .height(Size.INLINE)
              .fontSize(FontSize.ROW)
              .fontColor($r('app.color.text_primary'))
              .backgroundColor($r('app.color.field'))
              .borderRadius(Radius.CONTROL)
              .margin({ right: Space.S })
              .onClick(() => {
                this.page = this.page - 1;
              })
          }
          Button(T('skip'), { type: ButtonType.Normal })
            .height(Size.INLINE)
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CONTROL)
            .enabled(!this.busy)
            .onClick(() => {
              const next: string[][] = this.selected.slice(0);
              next[this.page] = [];
              this.selected = next;
              const cus: string[] = this.custom.slice(0);
              cus[this.page] = '';
              this.custom = cus;
              if (this.isLast()) {
                this.onSubmit(this.buildAnswers());
              } else {
                this.page = this.page + 1;
              }
            })
          Blank()
          Button(this.isLast() ? (this.busy ? T('committing') : T('commit')) : T('next_2'), { type: ButtonType.Normal })
            .height(Size.INLINE)
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_on_accent'))
            .backgroundColor($r('app.color.accent'))
            .borderRadius(Radius.CONTROL)
            .enabled(!this.busy)
            .onClick(() => {
              if (this.isLast()) {
                this.onSubmit(this.buildAnswers());
              } else {
                this.page = this.page + 1;
              }
            })
        }
        .width('100%')
        .margin({ top: Space.M })
      }
    }
    .width('100%')
    .padding(Space.M)
    .backgroundColor($r('app.color.surface_raised'))
    .border({ width: 1, color: $r('app.color.accent'), radius: Radius.GROUP })
  }
}
