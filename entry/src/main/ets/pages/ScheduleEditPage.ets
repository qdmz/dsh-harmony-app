/**
 * 定时任务：新建 / 编辑表单。
 *
 * 契约（宿主 lib/mobile/schedule-edit.js）：
 *  - 新建 POST /schedule/create { title, prompt, timing, target? }
 *  - 编辑 POST /schedule/update { id, patch, expectedUpdatedAt? }，patch ⊆ { title, prompt, timing, target, active }
 *  - timing 只收 snake_case：every → { kind:'every', every_seconds }；cron → { kind:'cron', cron:{ expression, time_zone } }
 *  - target：new_once（首次新建会话、之后复用）/ new（每次新建）/ session（固定会话）；
 *    new / new_once 可带 create:{ cwd, agentPreset } 指定工作目录与 Agent 预设。
 *  - 新建接口没有 active：要「建好即停用」时紧跟一次 /schedule/pause。
 *  - 契约里任务没有「模型」字段；能选的是 Agent 预设（/agent-presets），模型由预设或宿主默认决定。
 *
 * 路由参数：recordJson（编辑时传整条任务 JSON，新建时不传）。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { localTimeZone, openClient } from '../common/ClientFactory';
import { AgentPresetItem, ApiError, ScheduleRecord, WorkspaceItem } from '../common/Models';
import { FontSize, Radius, Size, Space } from '../common/Design';

interface ScheduleEditParams {
  recordJson?: string;
}

interface UnitChoice {
  label: string;
  seconds: number;
}

interface TargetChoice {
  kind: string;
  label: string;
}

const MODE_EVERY: string = 'every';
const MODE_CRON: string = 'cron';
const MODE_KEEP: string = 'keep';

function units(): UnitChoice[] {
  return [
    { label: '分钟', seconds: 60 },
    { label: '小时', seconds: 3600 },
    { label: '天', seconds: 86400 }
  ];
}

function targets(): TargetChoice[] {
  return [
    { kind: 'new_once', label: '新会话（之后复用）' },
    { kind: 'new', label: '每次新会话' }
  ];
}

function splitEvery(seconds: number): UnitChoice {
  if (seconds % 86400 === 0) {
    return units()[2];
  }
  if (seconds % 3600 === 0) {
    return units()[1];
  }
  return units()[0];
}

function cronLooksValid(expr: string): boolean {
  const parts: string[] = expr.trim().split(' ').filter((p: string) => p.length > 0);
  return parts.length === 5 || parts.length === 6;
}

@Entry
@Component
struct ScheduleEditPage {
  @State editing: boolean = false;
  @State title: string = '';
  @State prompt: string = '';
  @State mode: string = MODE_EVERY;
  @State everyText: string = '1';
  @State everyUnit: number = 86400;
  @State cronExpr: string = '0 9 * * *';
  @State timeZone: string = 'Asia/Shanghai';
  @State targetKind: string = 'new_once';
  @State cwd: string = '';
  @State agentPreset: string = '';
  @State active: boolean = true;
  @State workspaces: WorkspaceItem[] = [];
  @State presets: AgentPresetItem[] = [];
  @State saving: boolean = false;
  @State errorText: string = '';
  @State keepRuleText: string = '';
  @State sessionTargetText: string = '';
  private client: ApiClient | null = null;
  private recordId: string = '';
  private updatedAt: string = '';
  private origActive: boolean = true;
  private origTargetKind: string = '';

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    this.timeZone = localTimeZone();
    const params = router.getParams() as ScheduleEditParams;
    if (params && params.recordJson) {
      try {
        const r: ScheduleRecord = JSON.parse(params.recordJson) as ScheduleRecord;
        this.fillFrom(r);
      } catch (e) {
        this.errorText = '任务数据读不出来，请返回刷新后再试';
      }
    }
    this.client = await openClient(this.ctx());
    if (!this.client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    void this.loadChoices();
  }

  private fillFrom(r: ScheduleRecord): void {
    this.editing = true;
    this.recordId = r.id;
    this.updatedAt = r.updatedAt ? r.updatedAt : '';
    this.title = r.title;
    this.prompt = r.prompt ? r.prompt : '';
    this.active = r.status !== 'paused' && r.state === 'active';
    this.origActive = this.active;
    if (r.kind === 'every' && r.everySeconds) {
      this.mode = MODE_EVERY;
      const u: UnitChoice = splitEvery(r.everySeconds);
      this.everyUnit = u.seconds;
      this.everyText = String(r.everySeconds / u.seconds);
    } else if (r.kind === 'cron' && r.expression) {
      this.mode = MODE_CRON;
      this.cronExpr = r.expression;
      if (r.timeZone) {
        this.timeZone = r.timeZone;
      }
    } else {
      // daily / weekly / at / after / rrule：表单不重画这些规则，默认保持原样，用户可改成间隔或 cron。
      this.mode = MODE_KEEP;
      this.keepRuleText = `${r.kind}${r.time ? ' ' + r.time : ''}${r.timeZone ? '（' + r.timeZone + '）' : ''}`;
    }
    if (r.target) {
      this.origTargetKind = r.target.kind;
      if (r.target.kind === 'session') {
        this.targetKind = 'session';
        this.sessionTargetText = r.target.sessionId ? r.target.sessionId : '';
      } else {
        this.targetKind = r.target.kind;
        if (r.target.create) {
          this.cwd = r.target.create.cwd ? r.target.create.cwd : '';
          this.agentPreset = r.target.create.agentPreset ? r.target.create.agentPreset : '';
        }
      }
    } else if (r.sessionId) {
      this.origTargetKind = 'session';
      this.targetKind = 'session';
      this.sessionTargetText = r.sessionId;
    }
  }

  async loadChoices(): Promise<void> {
    if (!this.client) {
      return;
    }
    try {
      this.workspaces = (await this.client.getWorkspaces(false)).filter((w: WorkspaceItem) => !!w.path);
    } catch (e) {
      this.workspaces = [];
    }
    try {
      this.presets = await this.client.getAgentPresets();
    } catch (e) {
      this.presets = [];
    }
  }

  private buildTiming(): Record<string, Object> | null {
    if (this.mode === MODE_EVERY) {
      const n: number = Number(this.everyText.trim());
      if (isNaN(n) || n <= 0) {
        this.errorText = '间隔要是大于 0 的数字';
        return null;
      }
      const t: Record<string, Object> = { 'kind': 'every', 'every_seconds': Math.round(n * this.everyUnit) };
      return t;
    }
    if (this.mode === MODE_CRON) {
      if (!cronLooksValid(this.cronExpr)) {
        this.errorText = 'cron 表达式要有 5 段（分 时 日 月 周），例如 0 9 * * 1-5';
        return null;
      }
      if (!this.timeZone.trim()) {
        this.errorText = 'cron 需要时区（IANA 名，例如 Asia/Shanghai）';
        return null;
      }
      const inner: Record<string, Object> = { 'expression': this.cronExpr.trim(), 'time_zone': this.timeZone.trim() };
      const t: Record<string, Object> = { 'kind': 'cron', 'cron': inner };
      return t;
    }
    return null;
  }

  private buildTarget(): Record<string, Object> {
    const target: Record<string, Object> = { 'kind': this.targetKind };
    const spec: Record<string, Object> = {};
    if (this.cwd.trim()) {
      spec['cwd'] = this.cwd.trim();
    }
    if (this.agentPreset) {
      spec['agentPreset'] = this.agentPreset;
    }
    if (Object.keys(spec).length > 0) {
      target['create'] = spec;
    }
    return target;
  }

  async save(): Promise<void> {
    if (!this.client || this.saving) {
      return;
    }
    this.errorText = '';
    const title: string = this.title.trim();
    if (!title || title.length > 120) {
      this.errorText = '名称必填，且不超过 120 字';
      return;
    }
    if (!this.prompt.trim()) {
      this.errorText = '提示词不能为空';
      return;
    }
    if (this.prompt.length > 4000) {
      this.errorText = '提示词最长 4000 字';
      return;
    }
    let timing: Record<string, Object> | null = null;
    if (this.mode !== MODE_KEEP) {
      timing = this.buildTiming();
      if (timing === null) {
        return;
      }
    }
    this.saving = true;
    try {
      if (!this.editing) {
        if (timing === null) {
          return;
        }
        const rec: ScheduleRecord = await this.client.createSchedule(title, this.prompt, timing, this.buildTarget());
        if (!this.active) {
          await this.client.scheduleAction('pause', rec.id);
        }
        promptAction.showToast({ message: this.active ? '定时任务已创建' : '已创建（停用中）' });
      } else {
        const patch: Record<string, Object> = { 'title': title, 'prompt': this.prompt };
        if (timing !== null) {
          patch['timing'] = timing;
        }
        if (this.targetKind !== 'session') {
          patch['target'] = this.buildTarget();
        }
        if (this.active !== this.origActive) {
          patch['active'] = this.active;
        }
        await this.client.updateSchedule(this.recordId, patch, this.updatedAt);
        promptAction.showToast({ message: '已保存' });
      }
      router.back();
    } catch (e) {
      if (e instanceof ApiError) {
        if (e.code === 'schedule_conflict') {
          this.errorText = '这条任务刚在别处被改过：返回列表刷新后再改';
        } else if (e.httpStatus === 503) {
          this.errorText = '这台电脑的 DSH 没有定时任务服务（或版本过旧）';
        } else {
          this.errorText = e.userText();
        }
      } else {
        this.errorText = '保存失败：' + (e as Error).message;
      }
    } finally {
      this.saving = false;
    }
  }

  @Builder
  sectionTitle(text: string) {
    Text(text)
      .fontSize(FontSize.SECTION)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
      .padding({ left: Space.PAGE + Space.XS, top: Space.L, bottom: Space.XS })
  }

  @Builder
  chip(label: string, on: boolean, action: () => void) {
    Text(label)
      .fontSize(FontSize.COMPACT)
      .fontColor(on ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
      .backgroundColor(on ? $r('app.color.accent') : $r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
      .margin({ right: Space.S, bottom: Space.S })
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .onClick(() => {
        action();
      })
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
        Text(this.editing ? '编辑定时任务' : '新建定时任务')
          .fontSize(FontSize.HEADER)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        Text(this.saving ? '保存中…' : '保存')
          .fontSize(FontSize.ROW)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .opacity(this.saving ? 0.5 : 1)
          .onClick(() => {
            void this.save();
          })
      }
      .width('100%')
      .height(Size.HEADER)
      .padding({ left: Space.XS, right: Space.S })

      Scroll() {
        Column() {
          if (this.errorText) {
            Text(this.errorText)
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.danger'))
              .width('100%')
              .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
          }

          this.sectionTitle('名称')
          TextInput({ placeholder: '例如：每日提交总结', text: this.title })
            .height(Size.ROW)
            .backgroundColor($r('app.color.surface_raised'))
            .borderRadius(Radius.CONTROL)
            .margin({ left: Space.PAGE, right: Space.PAGE })
            .maxLength(120)
            .onChange((v: string) => {
              this.title = v;
            })

          this.sectionTitle('提示词（到点发给助手的话）')
          TextArea({ placeholder: '例如：总结昨天仓库里的提交，列出需要我关注的改动', text: this.prompt })
            .height(140)
            .backgroundColor($r('app.color.surface_raised'))
            .borderRadius(Radius.CONTROL)
            .margin({ left: Space.PAGE, right: Space.PAGE })
            .onChange((v: string) => {
              this.prompt = v;
            })

          this.sectionTitle('调度方式')
          Flex({ wrap: FlexWrap.Wrap }) {
            this.chip('固定间隔', this.mode === MODE_EVERY, () => {
              this.mode = MODE_EVERY;
            })
            this.chip('cron 表达式', this.mode === MODE_CRON, () => {
              this.mode = MODE_CRON;
            })
            if (this.keepRuleText) {
              this.chip('保持原规则', this.mode === MODE_KEEP, () => {
                this.mode = MODE_KEEP;
              })
            }
          }
          .padding({ left: Space.PAGE, right: Space.PAGE })

          if (this.mode === MODE_EVERY) {
            Row() {
              Text('每')
                .fontSize(FontSize.ROW)
                .fontColor($r('app.color.text_primary'))
                .margin({ right: Space.S })
              TextInput({ text: this.everyText })
                .type(InputType.Number)
                .width(88)
                .height(Size.INLINE)
                .backgroundColor($r('app.color.surface_raised'))
                .borderRadius(Radius.CONTROL)
                .onChange((v: string) => {
                  this.everyText = v;
                })
              ForEach(units(), (u: UnitChoice) => {
                Text(u.label)
                  .fontSize(FontSize.COMPACT)
                  .fontColor(this.everyUnit === u.seconds ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
                  .backgroundColor(this.everyUnit === u.seconds ? $r('app.color.accent') : $r('app.color.field'))
                  .borderRadius(Radius.CHIP)
                  .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                  .margin({ left: Space.S })
                  .onClick(() => {
                    this.everyUnit = u.seconds;
                  })
              }, (u: UnitChoice) => u.label)
            }
            .width('100%')
            .padding({ left: Space.PAGE, right: Space.PAGE })
          } else if (this.mode === MODE_CRON) {
            Column() {
              TextInput({ placeholder: '分 时 日 月 周，例如 0 9 * * 1-5', text: this.cronExpr })
                .height(Size.ROW)
                .backgroundColor($r('app.color.surface_raised'))
                .borderRadius(Radius.CONTROL)
                .onChange((v: string) => {
                  this.cronExpr = v;
                })
              TextInput({ placeholder: '时区（IANA），例如 Asia/Shanghai', text: this.timeZone })
                .height(Size.ROW)
                .backgroundColor($r('app.color.surface_raised'))
                .borderRadius(Radius.CONTROL)
                .margin({ top: Space.S })
                .onChange((v: string) => {
                  this.timeZone = v;
                })
            }
            .width('100%')
            .padding({ left: Space.PAGE, right: Space.PAGE })
          } else {
            Text(`沿用原有规则：${this.keepRuleText}（手机上只编辑间隔与 cron 两种）`)
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .padding({ left: Space.PAGE, right: Space.PAGE })
          }

          this.sectionTitle('投递到')
          if (this.targetKind === 'session') {
            Text(`固定会话 ${this.sessionTargetText}（在电脑上建的；手机上保持不变）`)
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .padding({ left: Space.PAGE, right: Space.PAGE })
          } else {
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(targets(), (t: TargetChoice) => {
                this.chip(t.label, this.targetKind === t.kind, () => {
                  this.targetKind = t.kind;
                })
              }, (t: TargetChoice) => t.kind)
            }
            .padding({ left: Space.PAGE, right: Space.PAGE })

            this.sectionTitle('工作目录（新会话在这里开）')
            TextInput({ placeholder: '留空 = 宿主默认目录', text: this.cwd })
              .height(Size.ROW)
              .backgroundColor($r('app.color.surface_raised'))
              .borderRadius(Radius.CONTROL)
              .margin({ left: Space.PAGE, right: Space.PAGE })
              .onChange((v: string) => {
                this.cwd = v;
              })
            if (this.workspaces.length > 0) {
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(this.workspaces, (w: WorkspaceItem) => {
                  this.chip(w.title ? w.title : (w.path ? w.path : w.workspaceId), this.cwd === w.path, () => {
                    this.cwd = w.path ? w.path : '';
                  })
                }, (w: WorkspaceItem) => w.workspaceId)
              }
              .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
            }

            this.sectionTitle('Agent 预设（决定新会话用的 agent 与模型）')
            Flex({ wrap: FlexWrap.Wrap }) {
              this.chip('宿主默认', this.agentPreset === '', () => {
                this.agentPreset = '';
              })
              ForEach(this.presets, (p: AgentPresetItem) => {
                this.chip(p.name ? p.name : p.id, this.agentPreset === p.id, () => {
                  this.agentPreset = p.id;
                })
              }, (p: AgentPresetItem) => p.id)
            }
            .padding({ left: Space.PAGE, right: Space.PAGE })
          }

          Row() {
            Column() {
              Text('启用')
                .fontSize(FontSize.ROW)
                .fontColor($r('app.color.text_primary'))
              Text(this.active ? '到点自动执行' : '停用后不计时，随时可恢复')
                .fontSize(FontSize.CAPTION)
                .fontColor($r('app.color.text_tertiary'))
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            Toggle({ type: ToggleType.Switch, isOn: this.active })
              .selectedColor($r('app.color.accent'))
              .onChange((on: boolean) => {
                this.active = on;
              })
          }
          .width('100%')
          .height(Size.ROW_DOUBLE)
          .padding({ left: Space.M, right: Space.M })
          .backgroundColor($r('app.color.surface_raised'))
          .borderRadius(Radius.GROUP)
          .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.L })

          Text('手机端不能直接指定模型：契约的定时任务字段里没有 model，模型由所选 Agent 预设或宿主默认决定。')
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M, bottom: Space.XXL })
        }
        .width('100%')
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg_subtle'))
  }
}
