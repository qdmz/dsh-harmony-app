/**
 * 一轮的「过程」：可折叠的步骤清单（思考、工具调用）。
 *
 * 宿主只下发每步的摘要与位置（turnProcess.steps / session/live-steps），正文不在线上；
 * 点开某一步时由页面按位置去 /session/step 取详情（参数、输出、diff、思考全文）。
 * 运行中的轮默认展开并显示最新一步，已结束的轮默认收起。
 */
import { TurnStep } from '../common/Models';
import { FontSize, MONO_FONT, Radius, Space } from '../common/Design';
import { T, TF } from '../common/I18n';

/** 工具名 → 中文类别（只用于显示）。 */
export function toolLabel(name?: string): string {
  if (!name) {
    return T('tools');
  }
  if (name === 'bash' || name === 'pwsh' || name === 'terminal_send' || name === 'terminal' || name === 'powershell') {
    return T('command');
  }
  if (name === 'read' || name === 'read_image') {
    return T('read');
  }
  if (name === 'write') {
    return T('write');
  }
  if (name === 'edit' || name === 'str_replace_editor' || name === 'apply_patch') {
    return T('edit_2');
  }
  if (name === 'grep' || name === 'glob') {
    return T('search');
  }
  if (name === 'web_search') {
    return T('web_search');
  }
  if (name === 'web_fetch') {
    return T('fetch_web_page');
  }
  if (name === 'todo_write') {
    return T('task_list');
  }
  if (name === 'exit_plan_mode') {
    return T('plan');
  }
  if (name.startsWith('subagent') || name === 'task' || name === 'agent') {
    return T('subagents');
  }
  if (name.startsWith('schedule')) {
    return T('schedules');
  }
  return name;
}

export function stateText(state?: string): string {
  if (state === 'running') {
    return T('in_progress');
  }
  if (state === 'error') {
    return T('failed');
  }
  if (state === 'stopped') {
    return T('stopped');
  }
  return T('done');
}

interface KeyedStep {
  step: TurnStep;
  key: string;
}

@Component
export struct ProcessView {
  @Prop steps: TurnStep[] = [];
  /** 本轮是否还在跑（直播清单为 true）。 */
  @Prop live: boolean = false;
  @State expanded: boolean = false;
  @State touched: boolean = false;
  onOpenStep: (step: TurnStep) => void = (step: TurnStep) => {
  };

  private isOpen(): boolean {
    return this.touched ? this.expanded : this.live;
  }

  private keyed(): KeyedStep[] {
    const out: KeyedStep[] = [];
    for (let i = 0; i < this.steps.length; i++) {
      const s: TurnStep = this.steps[i];
      const k: KeyedStep = {
        step: s,
        key: `${i}:${s.kind}:${s.callId ? s.callId : ''}:${s.state ? s.state : ''}:${s.summary ? s.summary.length : 0}`
      };
      out.push(k);
    }
    return out;
  }

  private headline(): string {
    let errors: number = 0;
    let running: TurnStep | null = null;
    for (const s of this.steps) {
      if (s.state === 'error') {
        errors++;
      }
      if (s.state === 'running') {
        running = s;
      }
    }
    if (this.live && running !== null) {
      const r: TurnStep = running;
      const label: string = r.kind === 'think' ? T('thinking_2') : toolLabel(r.name);
      return `${label}${r.summary ? ' · ' + r.summary : ''}`;
    }
    const base: string = TF('process_steps', this.steps.length);
    return errors > 0 ? TF('steps_failed', base, errors) : base;
  }

  private iconOf(s: TurnStep): string {
    if (s.state === 'running') {
      return '◌';
    }
    if (s.state === 'error') {
      return '✕';
    }
    if (s.state === 'stopped') {
      return '■';
    }
    return s.kind === 'think' ? '◇' : '✓';
  }

  private iconColor(s: TurnStep): ResourceColor {
    if (s.state === 'error') {
      return $r('app.color.danger');
    }
    if (s.state === 'running') {
      return $r('app.color.accent');
    }
    if (s.state === 'stopped') {
      return $r('app.color.warning');
    }
    return $r('app.color.text_tertiary');
  }

  build() {
    Column() {
      Row() {
        Text(this.isOpen() ? '▾' : '▸')
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_tertiary'))
          .width(16)
        if (this.live) {
          LoadingProgress()
            .width(14)
            .height(14)
            .color($r('app.color.accent'))
            .margin({ right: Space.XS })
        }
        Text(this.headline())
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .width('100%')
      .height(32)
      .onClick(() => {
        this.expanded = !this.isOpen();
        this.touched = true;
      })

      if (this.isOpen()) {
        Column() {
          ForEach(this.keyed(), (k: KeyedStep) => {
            Row() {
              Text(this.iconOf(k.step))
                .fontSize(FontSize.SECTION)
                .fontColor(this.iconColor(k.step))
                .width(18)
              Text(k.step.kind === 'think' ? T('thinking') : toolLabel(k.step.name))
                .fontSize(FontSize.SECTION)
                .fontColor($r('app.color.text_primary'))
                .margin({ right: Space.S })
              Text(k.step.summary ? k.step.summary : '')
                .fontSize(FontSize.SECTION)
                .fontFamily(k.step.kind === 'tool' ? MONO_FONT : 'HarmonyOS Sans')
                .fontColor($r('app.color.text_secondary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              Text('›')
                .fontSize(FontSize.ROW)
                .fontColor($r('app.color.text_tertiary'))
            }
            .width('100%')
            .height(36)
            .padding({ left: Space.XS, right: Space.XS })
            .borderRadius(Radius.COMPACT)
            .onClick(() => {
              this.onOpenStep(k.step);
            })
          }, (k: KeyedStep) => k.key)
        }
        .width('100%')
        .padding({ left: Space.S })
        .border({ width: { left: 1 }, color: $r('app.color.divider') })
        .margin({ left: 6 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
